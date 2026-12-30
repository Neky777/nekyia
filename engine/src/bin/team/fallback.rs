//! One guarded handoff for an automatically selected first assignment.
//! The bridge keeps its own task in memory. No terminal, history, provider
//! message or worker-authored instruction is sent to the next harness.
use super::*;

impl Team {
    pub(crate) fn remember_route(&mut self, args: &Value, row: &Value) {
        if self.cfg.get("swarmMinutes").is_some()
            || !self.cfg["leader"].is_string()
            || row["reviewOf"].is_string()
            || !row["retryOf"].is_null()
        {
            return;
        }
        let mut candidates: Vec<_> = self
            .roster
            .slots
            .iter()
            .filter(|s| s.kind != row["profile"])
            .map(|s| s.id.as_str())
            .collect();
        if let Some(list) = args["candidates"].as_array() {
            candidates = list
                .iter()
                .filter_map(Value::as_str)
                .filter(|id| candidates.contains(id))
                .collect();
        }
        if candidates.is_empty() {
            return;
        }
        let Some(id) = row["id"].as_str() else { return };
        let mut plan = json!({"task":args["task"],"title":row["title"],"id":id,
                              "resume_workspace":true,"candidates":candidates});
        if let Some(workload) = args.get("workload") {
            plan["workload"] = workload.clone();
        }
        if let Some(paths) = row.get("paths") {
            plan["paths"] = paths.clone();
        }
        // Reuse the sensitivity and size checks before retaining anything.
        if transfer::assignment(&plan, row, self.cfg["isolated"] == true).is_ok() {
            self.backups.insert(id.to_owned(), plan);
        }
    }

    pub(crate) fn route_limit(&mut self, id: &str) -> Result<Value> {
        let _pool = crate::live::current_assignment(&self.cfg)?;
        let owner = self.recovery_owner()?;
        let row = read(self.state(), id)?;
        let mut plan = self.backups.get(id).ok_or("no automatic route")?.clone();
        if !owned(&row, owner)
            || row["blocker"] != "limit"
            || row["status"] != "idle"
            || row["turns"] != 1
            || !row["retryOf"].is_null()
            || !row["replacement"].is_null()
            || !row["reviewOf"].is_null()
            || !row["revisionFrom"].is_null()
            || row["paths"] != plan["paths"]
            || row["workspace"] != id
            || row["isolated"] != (self.cfg["isolated"] == true)
            || row["github"].is_object() != (self.cfg["github"] == true)
            || (row["github"].is_object() && !github::can_continue(&row))
            || !self.live.contains_key(id)
            || self
                .state()
                .join(format!("{id}.cancel"))
                .try_exists()
                .unwrap_or(true)
        {
            return Err("inspect original assignment");
        }
        // Even undeclared shared edits could conflict. Wait for the other
        // shared terminals to close. Isolated branches are independent.
        if row["isolated"] != true && self.live.len() != 1 {
            return Err("other shared terminals are open");
        }
        let pick = self.capacity().recommend(&self.roster, &plan)?;
        let next = pick["profile"]
            .as_str()
            .ok_or("no alternate profile available")?;
        let slot = self.roster.resolve(next, true)?;
        if row["profile"] == slot.kind {
            return Err("same harness");
        }
        self.admit(slot)?;
        plan["profile"] = json!(next);
        let fields = plan.as_object_mut().unwrap();
        fields.remove("candidates");
        fields.remove("workload");
        // Recheck the same idle turn in the guard. Only the holder can
        // authorize release; a draft or a pending paste vetoes the attempt.
        terminal::release_idle(self.state(), id, true)?;
        self.backups.remove(id);
        self.await_exit(id);
        let closed = read(self.state(), id)?;
        if !self.closed_for_retry(id, &closed)
            || closed["status"] != "done"
            || closed["blocker"] != "limit"
            || closed["turns"] != 1
        {
            return Err("original worker not safely closed");
        }
        // Normal handoff checks generation, lease, worktree, branch, scope,
        // reciprocal lineage, capacity and atomic launch rollback again.
        let next = self.transfer(&plan)?;
        Ok(
            json!({"kind":"handoff", "reason":"limit","id":id,"status":"done",
            "replacement":next["id"],"slot":next["slot"]}),
        )
    }
}
