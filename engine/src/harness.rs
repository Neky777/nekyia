//! One build-time capability catalog for the desktop, team bridge and Linux launcher.
//! Only the bundled catalog is trusted. A supplied team spec cannot add roles.
use serde_json::Value;
use std::sync::LazyLock;

static CATALOG: LazyLock<Vec<Value>> =
    LazyLock::new(|| serde_json::from_str(include_str!("../harnesses.json")).unwrap());

fn capabilities(kind: &str) -> &'static Value {
    CATALOG
        .iter()
        .find(|row| row["kind"] == kind)
        .unwrap_or(&Value::Null)
}

pub fn worker(kind: &str) -> bool {
    capabilities(kind)["worker"] == true
}

// A team role does not imply that the library can safely install and
// remove files for this client. This is the same list the desktop offers.
pub fn extension_clients() -> impl Iterator<Item = &'static str> {
    CATALOG
        .iter()
        .filter(|entry| entry["managedExtensions"] == true)
        .filter_map(|entry| entry["kind"].as_str())
}

pub fn standby(kind: &str) -> bool {
    capabilities(kind)["standby"] == true
}

pub fn remote_kinds() -> impl Iterator<Item = &'static str> {
    // Catalog order is part of the project discovery response.
    CATALOG
        .iter()
        .filter(|entry| entry["remote"] == true)
        .filter_map(|entry| entry["kind"].as_str())
}

pub fn can_lead(kind: &str, mode: &str) -> bool {
    capabilities(kind)["lead"]
        .as_array()
        .is_some_and(|modes| modes.iter().any(|v| v == mode))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn roles_are_explicit_and_unknown_launches_fail_closed() {
        let mut seen = std::collections::HashSet::new();
        for entry in CATALOG.iter() {
            let kind = entry["kind"].as_str().unwrap();
            assert!(seen.insert(kind));
            assert!(entry["worker"].is_boolean() && entry["remote"].is_boolean());
            assert!(entry["standby"].is_boolean());
            assert!(entry["managedExtensions"].is_boolean());
            assert!(!standby(kind) || can_lead(kind, "develop"));
            for mode in entry["lead"].as_array().unwrap() {
                assert!(matches!(mode.as_str(), Some("coordinate" | "develop")));
                assert!(can_lead(kind, "develop"));
            }
            assert!(!can_lead(kind, "other"));
        }
        assert!(!worker("unknown") && !can_lead("unknown", "develop"));
        assert!(!worker("zsh") && !can_lead("zsh", "coordinate"));
    }
}
