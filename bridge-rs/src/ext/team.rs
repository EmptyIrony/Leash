//! The bridge's own extension: the team tools (hand_over, finish), in conversations created for a thread of the Team
//! board or granted to one. The Team is made after the hubs, so it is set once it exists.

use super::{AttachCtx, CallCtx, Extension};
use crate::json::Value;
use crate::rt::Cancel;
use crate::team::{team_hint_bare, Team, WeakTeam, TEAM_SERVER};
use std::sync::Mutex;

#[derive(Default)]
pub struct TeamExtension { team: Mutex<WeakTeam> }

impl TeamExtension {
    pub fn new() -> Self { Self::default() }
    pub fn set_team(&self, t: &Team) { *self.team.lock().unwrap() = t.downgrade(); }
    fn team(&self) -> Option<Team> { self.team.lock().unwrap().upgrade() }
}

impl Extension for TeamExtension {
    fn name(&self) -> &str { TEAM_SERVER }
    fn title(&self) -> &str { "Leash Team" }
    fn attach(&self, cx: &AttachCtx) -> Result<Value, String> { Ok(if cx.thread { obj! { "agent" => cx.agent_id } } else { Value::Null }) }
    fn instructions(&self, _: &Value) -> Result<Option<String>, String> { Ok(Some(team_hint_bare().to_string())) }
    fn tools(&self, b: &Value) -> Result<Vec<Value>, String> { Ok(self.team().map(|t| t.tool_defs(b.get("agent").str_or_empty())).unwrap_or_default()) }
    fn call(&self, tool: &str, args: &Value, cx: &CallCtx, _: &Cancel) -> Result<Value, String> {
        let t = self.team().ok_or("the Team board is not running")?;
        Ok(t.tool_call(cx.agent_id, cx.session_id.unwrap_or(""), tool, args))
    }
}
