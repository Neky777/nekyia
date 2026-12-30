//! Active assignments consume slots. Idle conversations and explicit blocker
//! signals are separate facts. Do not infer a provider quota from terminal text.
use super::{Result, Team, Value, json, read, roster};
use nekyia_session::team_space;
use std::collections::BTreeMap;
use std::os::unix::fs::MetadataExt;
use std::time::UNIX_EPOCH;

#[derive(Default)]
struct Counts {
    active: usize,
    idle: usize,
    blocked: BTreeMap<&'static str, usize>,
}

#[derive(Default)]
pub(super) struct Capacity<'a> {
    pub(super) active: usize,
    per_slot: BTreeMap<&'a str, Counts>,
    cooling: BTreeMap<String, u64>,
    now: u64,
}

fn cooldown_deadline(row: &Value, fallback: Option<u64>) -> Option<u64> {
    if row["blocker"] != "limit" {
        return None;
    }
    let delay = row["retryAfter"].as_u64()?;
    let start = row["resourceAt"].as_u64().or(fallback)?;
    Some(start.saturating_add(delay))
}

impl Team {
    pub(super) fn capacity(&self) -> Capacity<'_> {
        let now = team_space::now();
        let mut capacity = Capacity {
            now,
            ..Capacity::default()
        };
        for (id, (profile, _)) in &self.live {
            let row = read(self.state(), id).unwrap_or(Value::Null);
            let counts = capacity.per_slot.entry(profile).or_default();
            if row["status"] == "idle" {
                counts.idle += 1;
            } else {
                // An unreadable report cannot free a slot.
                capacity.active += 1;
                counts.active += 1;
            }
            if let Some(key) = ["limit", "connection", "access", "other"]
                .into_iter()
                .find(|&k| row["blocker"] == k)
            {
                *counts.blocked.entry(key).or_default() += 1;
            }
        }
        // A closed worker's explicit Retry-After still governs automatic
        // selection until its deadline. The immutable job record is the
        // durable source; never infer a quota from terminal text here.
        let Some(owner) = self.cfg["leader"].as_str() else {
            return capacity;
        };
        let Ok(entries) = std::fs::read_dir(self.state()) else {
            return capacity;
        };
        for entry in entries.flatten() {
            let name = entry.file_name();
            let Some(id) = name
                .to_str()
                .and_then(|s| s.strip_suffix(".json"))
                .filter(|id| super::safe_id(id))
            else {
                continue;
            };
            let Ok(meta) = entry.metadata() else {
                continue;
            };
            if !meta.is_file() || meta.nlink() != 1 {
                continue;
            }
            let Ok(row) = read(self.state(), id) else {
                continue;
            };
            if row["leader"] != owner {
                continue;
            }
            let fallback = meta
                .modified()
                .ok()
                .and_then(|time| time.duration_since(UNIX_EPOCH).ok())
                .map(|time| time.as_secs());
            let Some(until) = cooldown_deadline(&row, fallback) else {
                continue;
            };
            if until <= now {
                continue;
            }
            let Some(slot) = row["slot"].as_str().or_else(|| row["profile"].as_str()) else {
                continue;
            };
            capacity
                .cooling
                .entry(slot.to_owned())
                .and_modify(|current| *current = (*current).max(until))
                .or_insert(until);
        }
        capacity
    }
}

impl Capacity<'_> {
    pub(super) fn used(&self, id: &str) -> usize {
        self.per_slot.get(id).map_or(0, |c| c.active)
    }

    fn available(&self, roster: &roster::Roster, slot: &roster::Slot) -> usize {
        slot.quantity
            .saturating_sub(self.used(&slot.id))
            .min(roster.limit.saturating_sub(self.active))
    }

    pub(super) fn pool(&self, roster: &roster::Roster) -> Vec<Value> {
        roster
            .slots
            .iter()
            .map(|slot| {
                let counts = self.per_slot.get(slot.id.as_str());
                let mut entry = json!({
                    "profile":slot.id, "harness":slot.kind, "model":slot.model,
                    "effort":slot.effort, "quantity":slot.quantity, "active":self.used(&slot.id),
                    "idle":counts.map_or(0, |c| c.idle), "available":self.available(roster, slot)
                });
                if let Some(c) = counts.filter(|c| !c.blocked.is_empty()) {
                    entry["blockers"] = json!(c.blocked);
                }
                if let Some(until) = self.cooling.get(slot.id.as_str()) {
                    entry["retryAfter"] = json!(until.saturating_sub(self.now));
                    entry["retryAt"] = json!(until);
                }
                entry
            })
            .collect()
    }
}

// Compare the user's configured effort tiers, never guess model speed, price
// or capability from a brand name. An ordered shortlist takes priority.
fn tier(effort: Option<&str>) -> Option<u8> {
    match effort? {
        "none" | "minimal" | "off" => Some(0),
        "low" => Some(1),
        "medium" => Some(2),
        "high" => Some(3),
        "xhigh" => Some(4),
        "max" | "ultra" | "persistent" => Some(5),
        _ => None,
    }
}

impl Capacity<'_> {
    pub(super) fn recommend(&self, roster: &roster::Roster, args: &Value) -> Result<Value> {
        let workload = match args.get("workload") {
            None => "balanced",
            Some(v) => v.as_str().ok_or("invalid workload")?,
        };
        let target: u8 = match workload {
            "routine" => 1,
            "balanced" => 2,
            "complex" => 5,
            _ => return Err("choose routine, balanced or complex"),
        };
        let mut order = Vec::new();
        if let Some(values) = args.get("candidates") {
            let ids = values
                .as_array()
                .filter(|a| (1..=20).contains(&a.len()))
                .ok_or("provide 1..20 approved profiles")?;
            for v in ids {
                let id = v.as_str().ok_or("invalid candidate")?;
                if order.contains(&id) || !roster.slots.iter().any(|s| s.id == id) {
                    return Err("use distinct exact profiles from the current roster");
                }
                order.push(id);
            }
        }
        let mut free = false;
        let best = roster
            .slots
            .iter()
            .filter_map(|slot| {
                let rank = if order.is_empty() {
                    0
                } else {
                    order.iter().position(|&id| id == slot.id)?
                };
                let available = self.available(roster, slot);
                if available == 0 {
                    return None;
                }
                free = true;
                // A reported issue or an explicit Retry-After is a reason to
                // avoid automatic selection. Manual choice stays valid.
                if self.cooling.contains_key(slot.id.as_str())
                    || self
                        .per_slot
                        .get(slot.id.as_str())
                        .is_some_and(|c| !c.blocked.is_empty())
                {
                    return None;
                }
                let distance = tier(slot.effort.as_deref()).map_or(6, |v| v.abs_diff(target));
                let load = 1000 * self.used(&slot.id) / slot.quantity;
                Some(((rank, distance, load, std::cmp::Reverse(available)), slot))
            })
            .min_by_key(|(key, _)| *key);
        let Some((_, slot)) = best else {
            return Ok(json!({"profile":null, "workload":workload,
                "reason":if free { "reported_blocker" } else { "no_capacity" }}));
        };
        Ok(
            json!({"profile":slot.id, "workload":workload, "effort":slot.effort,
            "reason": if !order.is_empty() { "shortlist" } else if slot.effort.is_some() {
                "effort_and_load"
            } else { "cli_default" }}),
        )
    }
}

impl Team {
    // Select under the live controller's existing assignment lock. The same
    // admission, replacement, permission and draft checks still run afterwards.
    pub(super) fn assign(&mut self, name: &str, args: &Value) -> Result<Value> {
        let original = args;
        let mut resolved;
        let mut decision = None;
        let args = if args["profile"] == "auto" {
            let pick = self.capacity().recommend(&self.roster, args)?;
            if pick["profile"].is_null() {
                return Err(if pick["reason"] == "reported_blocker" {
                    "available candidates reported blockers; inspect get_team or choose explicitly"
                } else {
                    "no free candidate; wait for a result or change the shortlist"
                });
            }
            resolved = args.clone();
            resolved["profile"] = pick["profile"].clone();
            let map = resolved.as_object_mut().ok_or("invalid assignment")?;
            map.remove("candidates");
            map.remove("workload");
            decision = Some(pick);
            &resolved
        } else {
            if args.get("workload").is_some() || args.get("candidates").is_some() {
                return Err("workload and candidates require profile auto");
            }
            args
        };
        let mut row = match name {
            "spawn_agent" => self.start_assignment(args, false, None),
            "reassign_agent" => self.reassign(args),
            "handoff_agent" => self.transfer(args),
            _ => Err("invalid assignment"),
        }?;
        if let Some(pick) = decision {
            if name == "spawn_agent" {
                self.remember_route(original, &row);
            }
            row["selection"] = pick;
        }
        Ok(row)
    }
}

#[cfg(test)]
mod tests {
    use super::super::save;
    use super::*;
    use std::fs;
    use std::path::Path;

    const OWNER: &str = "11111111-1111-4111-8111-111111111111";
    const ID: &str = "aaaaaaaaaaaaaaaaaaaaaaaa";
    const SLOW: &str = "pi:slow#medium";
    const FAST: &str = "pi:fast#medium";

    fn fixture(test: impl FnOnce(&Path, &mut Team)) {
        let dir =
            std::env::temp_dir().join(format!("capacity-{}", super::super::unique().unwrap()));
        team_space::init(&dir).unwrap();
        let cfg = json!({
            "state": dir, "root": dir, "leader": OWNER, "isolated": true,
            "profiles": {"pi": "/unused"},
            "roster": {"lead": {}, "slots": [
                {"kind": "pi", "quantity": 1, "options": {"model": "slow", "effort": "medium"}},
                {"kind": "pi", "quantity": 1, "options": {"model": "fast", "effort": "medium"}}
            ]}
        });
        let roster = roster::Roster::parse(&cfg).unwrap();
        let mut team = Team::new(cfg, roster).unwrap();
        test(&dir, &mut team);
        drop(team);
        fs::remove_dir_all(dir).unwrap();
    }

    fn cooldown(dir: &Path, slot: &str, start: u64, delay: u64) {
        save(
            dir,
            &json!({
                "id": ID, "leader": OWNER, "status": "done", "interactive": true,
                "profile": "pi", "slot": slot, "blocker": "limit",
                "resourceAt": start, "retryAfter": delay
            }),
        )
        .unwrap();
    }

    #[test]
    fn closed_worker_retry_after_keeps_healthy_profiles_selectable() {
        fixture(|dir, team| {
            let now = team_space::now();
            cooldown(dir, SLOW, now, 600);
            assert!(team.live.is_empty());

            let capacity = team.capacity();
            let source = capacity.recommend(&team.roster, &json!({})).unwrap();
            assert_eq!(source["profile"], FAST);
            assert_eq!(source["reason"], "effort_and_load");

            let pool = capacity.pool(&team.roster);
            assert!(pool[0]["retryAfter"].as_u64().unwrap() > 590);
            assert!(pool[1]["retryAfter"].is_null());
        });
    }

    #[test]
    fn expired_or_unowned_retry_after_does_not_pin_a_profile() {
        fixture(|dir, team| {
            let now = team_space::now();
            cooldown(dir, SLOW, now.saturating_sub(10), 1);
            assert_eq!(
                team.capacity().recommend(&team.roster, &json!({})).unwrap()["profile"],
                SLOW
            );

            let mut row = read(dir, ID).unwrap();
            row["leader"] = json!("22222222-2222-4222-8222-222222222222");
            row["resourceAt"] = json!(now);
            row["retryAfter"] = json!(600);
            save(dir, &row).unwrap();
            assert_eq!(
                team.capacity().recommend(&team.roster, &json!({})).unwrap()["profile"],
                SLOW
            );
        });
    }

    #[test]
    fn explicit_retry_after_without_timestamp_uses_the_saved_record() {
        fixture(|dir, team| {
            save(
                dir,
                &json!({
                    "id": ID, "leader": OWNER, "status": "done", "interactive": true,
                    "profile": "pi", "slot": SLOW, "blocker": "limit",
                    "retryAfter": 600
                }),
            )
            .unwrap();
            assert_eq!(
                team.capacity().recommend(&team.roster, &json!({})).unwrap()["profile"],
                FAST
            );
        });
    }
}
