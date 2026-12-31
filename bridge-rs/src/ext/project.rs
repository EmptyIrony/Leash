//! The bridge's own extension for projects: the coordinator's tools (projects/tools.rs) and its instructions, in the
//! conversations created for a project's coordinator. The projects are made after the hubs, so they are set later.

use super::{AttachCtx, CallCtx, Extension, InstructionsCtx};
use crate::json::Value;
use crate::projects::{Projects, WeakProjects, PROJECT_SERVER};
use crate::rt::Cancel;
use std::sync::Mutex;

#[derive(Default)]
pub struct ProjectExtension { projects: Mutex<WeakProjects> }

impl ProjectExtension {
    pub fn new() -> Self { Self::default() }
    pub fn set_projects(&self, p: &Projects) { *self.projects.lock().unwrap() = p.downgrade(); }
    fn projects(&self) -> Option<Projects> { self.projects.lock().unwrap().upgrade() }
}

impl Extension for ProjectExtension {
    fn name(&self) -> &str { PROJECT_SERVER }
    fn title(&self) -> &str { "Leash Project" }
    fn attach(&self, cx: &AttachCtx) -> Result<Value, String> {
        let Some(pid) = cx.project else { return Ok(Value::Null) };
        Ok(self.projects().and_then(|p| p.attach_binding(pid, cx.forked_from)).unwrap_or_else(|| obj! { "project" => pid }))
    }
    fn instructions_for(&self, b: &Value, cx: &InstructionsCtx) -> Result<Option<String>, String> {
        Ok(self.projects().and_then(|p| p.instructions_for(b, cx.session_id)))
    }
    fn tools(&self, b: &Value) -> Result<Vec<Value>, String> { Ok(self.projects().map(|p| p.tool_defs(b.get("project").str_or_empty())).unwrap_or_default()) }
    fn call(&self, tool: &str, args: &Value, cx: &CallCtx, _: &Cancel) -> Result<Value, String> {
        let p = self.projects().ok_or("projects are not running")?;
        Ok(p.tool_call(cx.agent_id, cx.session_id.unwrap_or(""), tool, args))
    }
}
