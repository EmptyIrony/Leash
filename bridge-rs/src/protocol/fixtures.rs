//! One sample per protocol type in `fixtures/protocol/<Type>.json`. The Swift and Kotlin tests decode each into
//! their generated type and must encode the same JSON back, so the three copies of a type cannot drift apart.
//! `LEASH_REGEN_FIXTURES=1 cargo test protocol::` rewrites them.

use super::*;
use crate::json::{self, Value};
use std::collections::BTreeMap;
use std::fmt::Debug;
use std::path::Path;

/// Serializes, and checks that the bridge reads its own JSON back to the same value.
fn sample<T: Serialize + DeserializeOwned + PartialEq + Debug>(name: &'static str, t: T) -> (&'static str, Value) {
    let v = to_value(&t);
    let back: T = from_value(&v).unwrap_or_else(|e| panic!("{} does not read back: {}", name, e));
    assert_eq!(back, t, "{} round trip", name);
    (name, v)
}

fn quota_info() -> QuotaInfo {
    let bucket = |id: &str, window: &str, frac: Option<f64>, reset: Option<Millis>, cap: Option<f64>| QuotaBucket {
        id: id.into(), window: window.into(), remaining_fraction: frac, reset_ms: reset, baseline_cap_usd: cap,
    };
    QuotaInfo {
        plan_tier: Some("Max".into()),
        pools: vec![
            QuotaPool {
                id: "claude".into(), label: "Claude".into(), model: None, counts_in_summary: true,
                buckets: vec![
                    bucket("session", "5h", Some(0.38), Some(1797307200000), Some(40.0)),
                    bucket("weekly_all", "weekly", Some(0.11), Some(1797562800000), Some(300.0)),
                    bucket("extra", "other", None, None, None),
                ],
            },
            QuotaPool {
                id: "claude-fable".into(), label: "Claude · Fable".into(), model: Some("Fable".into()), counts_in_summary: false,
                buckets: vec![bucket("weekly:Fable", "weekly", Some(0.64), Some(1797562800000), Some(300.0))],
            },
        ],
        fetched_at: 1797300000000,
    }
}

fn prompt_cache() -> PromptCache {
    PromptCache {
        expires_at: 1797303000000, ttl_ms: 3600000, assumed: false, context_tokens: 200000, hit_usd: 0.04, miss_usd: 1.6, notable: true,
        saved_usd: Some(12.5),
    }
}

fn usage_report() -> UsageReport {
    let live = QuotaWindowTelemetry {
        key: "claude:claude:5h".into(), agent: "claude".into(), agent_label: "Claude Code".into(),
        pool_id: "claude".into(), pool_label: "Claude".into(), window: "5h".into(),
        window_duration_ms: 18000000, window_start_ms: 1797289200000, has_live_quota: true,
        window_spend_usd: 6.25, window_tokens: 3000000000, window_turns: 12,
        estimated_cap_usd: 20.83, baseline_cap_usd: 40.0, cap_source: QuotaCapSource::Observed, counts_in_summary: true,
        plan_tier: Some("Max".into()), pool_model: None, remaining_fraction: Some(0.7), reset_ms: Some(1797307200000),
        implied_cap_usd: Some(20.83), observed_cap_usd: Some(19.5), observed_samples: Some(3), custom_cap_usd: None,
        first_turn_ms: None,
    };
    let ledger = QuotaWindowTelemetry {
        key: "codex:codex:weekly".into(), agent: "codex".into(), agent_label: "Codex".into(),
        pool_id: "codex".into(), pool_label: "Codex".into(), window: "weekly".into(),
        window_duration_ms: 604800000, window_start_ms: 1796695200000, has_live_quota: false,
        window_spend_usd: 3.0, window_tokens: 1500, window_turns: 1,
        estimated_cap_usd: 120.0, baseline_cap_usd: 100.0, cap_source: QuotaCapSource::Custom, counts_in_summary: true,
        plan_tier: None, pool_model: None, remaining_fraction: None, reset_ms: None,
        implied_cap_usd: None, observed_cap_usd: None, observed_samples: None, custom_cap_usd: Some(120.0),
        first_turn_ms: Some(1797290000000),
    };
    UsageReport {
        period: UsagePeriod::Days7,
        from_ms: 1796774400000,
        to_ms: 1797379200000,
        timezone: "Asia/Shanghai".into(),
        granularity: UsageGranularity::Day,
        generated_at: 1797300000000,
        totals: UsageTotals {
            turns: 13, cost_usd: 9.25, reported_cost_usd: 6.25, estimated_cost_usd: 3.0, external_cost_usd: 1.5,
            external_tokens: 1200, external_turns: 2, input_tokens: 4000, cached_read_tokens: 2999990000,
            cached_write_tokens: 2500, output_tokens: 1500, thought_tokens: 300, total_tokens: 3000001500,
            unpriced_models: vec!["mystery-model".into()],
        },
        previous: Some(UsagePrevious { cost_usd: 4.5, total_tokens: 1000, turns: 3 }),
        buckets: vec![UsageBucket {
            key: "2026-12-15".into(), label: "12/15".into(), start_ms: 1797264000000, end_ms: 1797350400000,
            cost_usd: 9.25, input_tokens: 4000, cached_read_tokens: 2999990000, cached_write_tokens: 2500,
            output_tokens: 1500, thought_tokens: 300, total_tokens: 3000001500, turns: 13,
            by_agent: BTreeMap::from([("claude".to_string(), 6.25), ("codex".to_string(), 3.0)]),
        }],
        by_agent: vec![UsageAgentRow {
            agent: "claude".into(), label: "Claude Code".into(), cost_usd: 6.25, reported_cost_usd: 6.25,
            estimated_cost_usd: 0.0, external_cost_usd: 1.5, external_tokens: 1200, external_turns: 2, turns: 12,
            input_tokens: 2000, cached_read_tokens: 2999990000, cached_write_tokens: 2500, output_tokens: 1000,
            thought_tokens: 300, total_tokens: 2999999800,
        }],
        by_model: vec![UsageModelRow {
            model: "claude-opus-5-5".into(), agent: "claude".into(), cost_usd: 6.25, cost_source: UsageCostSource::Mixed,
            turns: 12, external_turns: 2, input_tokens: 2000, cached_read_tokens: 2999990000, cached_write_tokens: 2500,
            output_tokens: 1000, thought_tokens: 300, total_tokens: 2999999800,
        }],
        quota_windows: vec![live, ledger],
        pricing: UsagePricingStatus { cache_synced_at: Some(1797296400000), cached_models: 42 },
    }
}

fn board_entry(id: &str, at: Millis, kind: BoardEntryKind) -> BoardEntry {
    BoardEntry {
        id: id.into(), at, kind, agent: None, text: None, event: None, detail: None, error: None, note: None, work: None,
        from: None, to: None, question: None, fresh: None, auto: None, files: None, images: None,
    }
}

fn board_thread() -> BoardThread {
    let e = board_entry;
    BoardThread {
        id: "a1b2c3".into(), title: "Fix the save migration".into(), created_at: 1797290000000, updated_at: 1797299000000,
        holder: Some("codex".into()), usual: Some("claude".into()), from: Some("claude".into()), held_since: 1797298000000,
        borrowed_from: Some("claude".into()), handoff: None,
        error: Some(BoardProblem { text: "Codex: the agent exited".into(), at: 1797298500000 }),
        sessions: BTreeMap::from([("claude".to_string(), "s-claude-1".to_string()), ("codex".to_string(), "s-codex-2".to_string())]),
        participants: vec!["claude".into(), "codex".into()],
        retired: vec![BoardRetired { agent: "codex".into(), session_id: "s-codex-1".into(), until: 1797297000000 }],
        step: "Reviewing the migration".into(), done_at: None,
        entries: vec![
            BoardEntry { text: Some("Old saves crash on load".into()), files: Some(vec![BoardFile { name: "save.json".into(), uri: "file:///Users/me/game/save.json".into(), size: Some(2048) }]), images: Some(1), ..e("e1", 1797290000000, BoardEntryKind::You) },
            BoardEntry { agent: Some("claude".into()), text: Some("Fixed: empty saves get a default slot.".into()), work: Some(BoardWork { ms: 240000, tools: 6 }), ..e("e2", 1797291000000, BoardEntryKind::Agent) },
            BoardEntry { from: Some("claude".into()), to: Some("codex".into()), question: Some("Review it".into()), ..e("e3", 1797292000000, BoardEntryKind::Handoff) },
            BoardEntry { agent: Some("claude".into()), text: Some("Branch fix/save-migration, one commit.".into()), note: Some(true), ..e("e4", 1797293000000, BoardEntryKind::Agent) },
            BoardEntry { from: Some("codex".into()), to: Some("codex".into()), question: Some("Start over".into()), fresh: Some(true), auto: Some(true), ..e("e5", 1797294000000, BoardEntryKind::Handoff) },
            BoardEntry { agent: Some("codex".into()), event: Some(BoardEvent::Stopped), ..e("e6", 1797295000000, BoardEntryKind::Event) },
            BoardEntry { event: Some(BoardEvent::Declined), detail: Some("Antigravity".into()), ..e("e7", 1797296000000, BoardEntryKind::Event) },
            BoardEntry { agent: Some("codex".into()), text: Some("the agent exited".into()), error: Some(true), ..e("e8", 1797298500000, BoardEntryKind::Event) },
        ],
        auto: 2,
        approval: Some(BoardApproval {
            from: "codex".into(), to: "agy".into(), note: "Reviewed; needs a UI pass.".into(), question: "Check the load screen".into(),
            fresh: false, reason: ApprovalReason::Offline, at: 1797298800000,
        }),
        next: Some(BoardNext { kind: BoardNextKind::HandOver, to: Some("claude".into()), at: 1797298900000 }),
        schedule: Some(BoardRun { id: "sch1".into(), at: 1797289200000, manual: false }),
        running: true, waiting: false,
    }
}

fn board_schedule() -> BoardSchedule {
    BoardSchedule {
        id: "sch1".into(), agent: "codex".into(), title: "Nightly triage".into(), text: "Check CI and file issues".into(), cwd: "/Users/me/game".into(),
        time: "08:30".into(), days: Some(vec![1, 2, 3, 4, 5]), enabled: true, next: Some(1797384600000), last_run_at: Some(1797289200000),
        last_thread_id: Some("a1b2c3".into()), error: Some(BoardProblem { text: "Codex is not running".into(), at: 1797289200000 }), starting: false,
    }
}

fn board() -> BoardSnapshot {
    let mut done = board_thread();
    done.id = "d4e5f6".into();
    done.title = "Ship 1.2".into();
    done.holder = None;
    done.from = None;
    done.borrowed_from = None;
    done.error = None;
    done.handoff = None;
    done.approval = None;
    done.next = Some(BoardNext { kind: BoardNextKind::Finish, to: None, at: 1797299500000 });
    done.done_at = Some(1797299600000);
    done.retired = vec![];
    done.schedule = Some(BoardRun { id: "sch1".into(), at: 1797299000000, manual: true });
    done.entries = vec![BoardEntry { agent: Some("claude".into()), event: Some(BoardEvent::Finished), detail: Some("Merged #12".into()), ..board_entry("f1", 1797299600000, BoardEntryKind::Event) }];
    done.running = false;
    let mut writing = board_thread();
    writing.id = "g7h8i9".into();
    writing.handoff = Some(BoardHandoff { from: "codex".into(), to: "claude".into(), question: "".into(), started_at: 1797299700000, fresh: true });
    writing.error = None;
    writing.approval = None;
    writing.next = None;
    writing.schedule = None;
    writing.running = false;
    writing.waiting = true;
    BoardSnapshot {
        members: vec![
            BoardMember { id: "claude".into(), label: "Claude Code".into(), ready: true, remote: false, home: "/Users/me".into(), working: true },
            BoardMember { id: "codex".into(), label: "Codex".into(), ready: false, remote: true, home: "/home/me".into(), working: false },
        ],
        threads: vec![board_thread(), writing],
        done: vec![done],
        done_today: 1,
        schedules: vec![board_schedule(), BoardSchedule { id: "sch2".into(), days: None, enabled: false, next: None, last_run_at: None, last_thread_id: None, error: None, starting: true, ..board_schedule() }],
        auto_limit: 6,
        standing: BTreeMap::from([("codex".to_string(), "You may merge pull requests you approved.".to_string())]),
        updated_at: 1797300000000,
    }
}

fn claude_agent() -> AgentSummary {
    AgentSummary {
        id: "claude".into(), label: "Claude Code".into(), state: AgentState::Ready, error: None, name: Some("Claude Code".into()), image_input: true,
        home: "/Users/me".into(), steering: true, turbo: false, btw: true, phone_use: false, undo: Some(UndoMode::Rewind), fork: true, can_update: true,
        update: Some(AgentUpdate {
            state: AgentUpdateStage::Updated, failure: None, detail: Some("Successfully updated from 2.1.283 to 2.1.290".into()),
            version: Some("2.1.290".into()), previous_version: Some("2.1.283".into()), at: 1797299000000,
        }),
        quota: Some(quota_info()), orchestrator: None,
    }
}

fn agy_agent() -> AgentSummary {
    AgentSummary {
        id: "agy".into(), label: "Antigravity".into(), state: AgentState::Down,
        error: Some(AgentProblem { kind: AgentProblemKind::Exited, code: Some(1), signal: Some("SIGKILL".into()), detail: Some("panic: out of memory | exit".into()), install: None }),
        name: None, image_input: false, home: "/Users/me".into(), steering: true, turbo: true, btw: false, phone_use: true, undo: Some(UndoMode::Fork),
        fork: false, can_update: true,
        update: Some(AgentUpdate {
            state: AgentUpdateStage::Failed, failure: Some(AgentUpdateFailure::RestartFailed), detail: Some("agy: command not found".into()),
            version: None, previous_version: Some("1.6.0".into()), at: 1797298000000,
        }),
        quota: None, orchestrator: Some(true),
    }
}

/// Codex with its adapter missing (and, the bridge's fallback, a second way: a configured command).
fn codex_agent() -> AgentSummary {
    AgentSummary {
        id: "codex".into(), label: "Codex".into(), state: AgentState::Down,
        error: Some(AgentProblem {
            kind: AgentProblemKind::NotInstalled, code: None, signal: None, detail: None,
            install: Some(vec![
                AgentInstall {
                    missing: MissingPiece::CodexAdapter, run: Some("npm install --prefix \"/Users/me/.leash/codex-acp\" @agentclientprotocol/codex-acp".into()),
                    command: None, config_path: None,
                },
                AgentInstall { missing: MissingPiece::Command, run: None, command: Some("codex-acp".into()), config_path: Some("/Users/me/.leash/config.json".into()) },
            ]),
        }),
        name: None, image_input: false, home: "/Users/me".into(), steering: false, turbo: false, btw: false, phone_use: false, undo: None,
        fork: false, can_update: false, update: None, quota: None, orchestrator: None,
    }
}

fn workspace_peer_summary() -> WorkspacePeerSummary {
    WorkspacePeerSummary {
        peer_id: "desktop-win-1".into(),
        name: "DESKTOP-14900K".into(),
        platform: WorkspacePeerPlatform::Windows,
        home: "C:\\Users\\me".into(),
        roots: vec!["D:\\Projects".into()],
        mcp_servers: vec![WorkspaceMcpServerInfo {
            id: "postgres".into(),
            name: "Postgres".into(),
            transport: "stdio".into(),
            tool_count: 2,
            tools: Some(vec![WorkspaceMcpToolSummary {
                name: "query".into(),
                description: Some("Run a read-only SQL query".into()),
                read_only: Some(true),
            }]),
            error: None,
        }],
        skills: vec![WorkspaceSkillInfo {
            name: "rust-audit".into(),
            description: "Audit Rust invariants and safety boundaries".into(),
            path: "C:\\Users\\me\\.claude\\skills\\rust-audit\\SKILL.md".into(),
            source: "claude".into(),
        }],
        online: true,
    }
}

fn session_workspace_ref() -> SessionWorkspaceRef {
    SessionWorkspaceRef {
        peer_id: "desktop-win-1".into(),
        peer_name: Some("DESKTOP-14900K".into()),
        root: "D:\\Projects\\Leash".into(),
        mcp_servers: Some(vec!["postgres".into()]),
        skills: Some(vec!["rust-audit".into()]),
    }
}

fn session_entry() -> SessionEntry {
    SessionEntry {
        session_id: "s-claude-1".into(), agent: "claude".into(), cwd: Some("/Users/me/game".into()), title: Some("Fix the save migration".into()),
        updated_at: Some("2026-12-15T09:30:00.000Z".into()), running: false, subagents: 0, loaded: true, pending: 1, locked_by: None,
        stop_reason: Some("end_turn".into()), turn_ended_at: Some(1797299000000), seen_at: Some(1797298000000), marked_unread: false,
        thread: Some(SessionThreadRef { id: "a1b2c3".into(), title: "Fix the save migration".into(), done: false, earlier: false }),
        project: Some(SessionProjectRef { id: "p1a2b3".into(), name: "Shop and UI".into(), task_id: Some("k7m2".into()), earlier: false, archived: false }),
        workspace: Some(session_workspace_ref()),
    }
}

fn project_stats() -> ProjectStats {
    ProjectStats { turns: 3, tools: 41, active_ms: 1260000, files: 4, adds: 182, dels: 37, commits: 2, checks_passed: 1, checks_failed: 1 }
}

/// A task stopped on a permission, in a worktree of its own, that came from another agent.
fn project_task() -> ProjectTask {
    let out = |id: &str, kind: ProjectOutputKind, label: &str, target: &str| ProjectOutput {
        id: id.into(), kind, label: label.into(), target: target.into(), at: 1797299000000, adds: None, dels: None, passed: None,
    };
    ProjectTask {
        id: "k7m2".into(), title: "Shop dialog freezes".into(), agent: "claude".into(), session_id: Some("s-claude-5".into()),
        earlier: vec![ProjectPastSession { agent: "codex".into(), session_id: "s-codex-3".into(), since: 1797290000000, until: 1797293000000 }],
        status: ProjectTaskStatus::WaitingOnYou, status_at: 1797299100000,
        wait: Some(ProjectTaskWait { reason: ProjectWaitReason::Permission, at: 1797299100000, request_key: Some("claude:r3".into()), detail: Some("git push origin shop-dialog".into()) }),
        running: true, step: "Found it: the tween never completes when the shop closes".into(), summary: Some("The close tween waits on a freed node.".into()),
        isolation: ProjectIsolation::Worktree,
        worktree: Some(ProjectWorktree {
            path: "/Users/me/.leash/worktrees/p1a2b3/k7m2".into(), branch: "leash/shop-dialog-freezes".into(), base: "main".into(),
            state: ProjectWorktreeState::Active, ahead: 2, dirty: true,
        }),
        handoff: Some(ProjectHandoff { to: "agy".into(), at: 1797299200000 }),
        outputs: vec![
            ProjectOutput { adds: Some(24), dels: Some(6), ..out("o1", ProjectOutputKind::File, "shop_dialog.gd", "/Users/me/game/ui/shop_dialog.gd") },
            out("o2", ProjectOutputKind::Commit, "Finish the close tween", "9f3c1ab"),
            out("o3", ProjectOutputKind::Branch, "leash/shop-dialog-freezes", "leash/shop-dialog-freezes"),
            out("o4", ProjectOutputKind::Doc, "Findings", "/Users/me/game/docs/shop.md"),
            ProjectOutput { passed: Some(false), ..out("o5", ProjectOutputKind::Check, "Unit tests", "npm test") },
            out("o6", ProjectOutputKind::Link, "PR #12", "https://example.com/pull/12"),
        ],
        spans: vec![ProjectSpan { start: 1797290000000, end: Some(1797291200000) }, ProjectSpan { start: 1797298000000, end: None }],
        stats: project_stats(), created_at: 1797290000000, updated_at: 1797299200000,
    }
}

/// A task being started: only what it cannot do without.
fn starting_task() -> ProjectTask {
    ProjectTask {
        id: "p9q4".into(), title: "Balance the first boss".into(), agent: "claude".into(), session_id: None, earlier: vec![], status: ProjectTaskStatus::Working,
        status_at: 1797299300000, wait: None, running: false, step: "".into(), summary: None, isolation: ProjectIsolation::Shared, worktree: None, handoff: None,
        outputs: vec![], spans: vec![], stats: ProjectStats::default(), created_at: 1797299300000, updated_at: 1797299300000,
    }
}

fn project_context_info() -> ProjectContextInfo {
    ProjectContextInfo { revision: 4, chars: 1820, preview: "# Shop\nGodot 4, C#. Never touch the save format.".into(), updated_at: Some(1797298000000), by: Some(ProjectAuthor::Coordinator) }
}

fn report_head() -> ProjectReportHead {
    ProjectReportHead { id: "r1".into(), at: 1797299400000, title: "Shop, day 2".into(), headline: "The freeze is fixed; the boss still needs numbers.".into() }
}

fn project() -> Project {
    Project {
        id: "p1a2b3".into(), name: "Shop and UI".into(), tint: ProjectTint::Cyan, agent: "claude".into(), cwd: "/Users/me/game".into(),
        workspace: None,
        coordinator: ProjectCoordinator {
            session_id: Some("s-claude-4".into()), since: 1797289000000, running: false, pending: 1, step: "Two tasks are out; one waits for you.".into(),
            context_used: Some(148000), context_size: Some(200000), crowded: true,
            earlier: vec![ProjectPastSession { agent: "claude".into(), session_id: "s-claude-3".into(), since: 1797200000000, until: 1797289000000 }],
            error: Some(BoardProblem { text: "Claude Code: overloaded".into(), at: 1797298500000 }),
        },
        tasks: vec![project_task(), starting_task()],
        counts: ProjectCounts { working: 1, waiting: 1, review: 0, done: 0 },
        stats: project_stats(), context: project_context_info(), reports: vec![report_head()],
        wakes: ProjectWakes { enabled: true, used: 12, limit: 12, held: true },
        created_at: 1797200000000, updated_at: 1797299300000,
    }
}

fn projects_board() -> ProjectsBoard {
    let bare = Project {
        id: "p4d5e6".into(), name: "Notes".into(), tint: ProjectTint::Amber, agent: "codex".into(),
        workspace: Some(SessionWorkspaceRef {
            peer_id: "win-14900k".into(), peer_name: Some("Windows Workstation".into()), root: "D:\\Projects\\Notes".into(),
            mcp_servers: Some(vec!["postgres".into()]), skills: Some(vec!["win-build".into()]),
        }),
        coordinator: ProjectCoordinator {
            session_id: None, since: 1797299500000, running: false, pending: 0, step: "".into(), context_used: None, context_size: None, crowded: false,
            earlier: vec![], error: None,
        },
        tasks: vec![], counts: ProjectCounts::default(), stats: ProjectStats::default(),
        context: ProjectContextInfo { revision: 0, chars: 0, preview: "".into(), updated_at: None, by: None }, reports: vec![],
        wakes: ProjectWakes { enabled: false, used: 0, limit: 12, held: false }, ..project()
    };
    ProjectsBoard {
        projects: vec![project(), bare],
        archived: vec![ArchivedProject { id: "p0".into(), name: "Tutorial".into(), tint: ProjectTint::Mint, agent: "agy".into(), tasks: 9, archived_at: 1797100000000 }],
        waiting: 2, updated_at: 1797299500000,
    }
}

fn project_samples() -> Vec<(&'static str, Value)> {
    let (p, k) = ("p1a2b3".to_string(), "k7m2".to_string());
    let entry = |id: &str, at: Millis, kind: ProjectEntryKind| ProjectEntry { id: id.into(), at, kind, agent: None, text: None, work: None, status: None, reason: None, to: None };
    vec![
        sample("ProjectsPush", ProjectsPush { board: projects_board() }),
        sample("ProjectsResult", ProjectsResult { board: ProjectsBoard { projects: vec![], archived: vec![], waiting: 0, updated_at: 1797299500000 } }),
        sample("ProjectResult", ProjectResult { project: project() }),
        sample("ProjectTaskResult", ProjectTaskResult { task: project_task() }),
        sample("ProjectTaskDetail", ProjectTaskDetail {
            task: starting_task(),
            entries: vec![
                ProjectEntry { text: Some("Find out why the shop dialog freezes.".into()), ..entry("n1", 1797290000000, ProjectEntryKind::Brief) },
                ProjectEntry { agent: Some("codex".into()), text: Some("The tween never ends.".into()), work: Some(BoardWork { ms: 1200000, tools: 18 }), ..entry("n2", 1797291200000, ProjectEntryKind::Agent) },
                ProjectEntry { agent: Some("codex".into()), to: Some("claude".into()), text: Some("Reproduced; the fix is in shop_dialog.gd.".into()), ..entry("n3", 1797293000000, ProjectEntryKind::Handoff) },
                ProjectEntry { text: Some("Keep the easing.".into()), ..entry("n4", 1797294000000, ProjectEntryKind::Coordinator) },
                ProjectEntry { text: Some("And add a test.".into()), ..entry("n5", 1797295000000, ProjectEntryKind::You) },
                ProjectEntry { status: Some(ProjectTaskStatus::WaitingOnYou), reason: Some(ProjectWaitReason::Decision), text: Some("Keep the old layout?".into()), ..entry("n6", 1797296000000, ProjectEntryKind::Status) },
            ],
        }),
        sample("ProjectContextResult", ProjectContextResult { markdown: "# Shop\nGodot 4, C#. Never touch the save format.\n".into(), info: project_context_info() }),
        sample("ProjectReport", ProjectReport {
            head: report_head(), body: "## What changed\n\n- The close tween finishes.\n".into(),
            metrics: vec![
                ProjectMetric { label: "Freezes".into(), value: "0".into(), tone: ProjectTone::Good },
                ProjectMetric { label: "Open questions".into(), value: "1".into(), tone: ProjectTone::Attention },
            ],
            counts: ProjectCounts { working: 1, waiting: 0, review: 1, done: 2 }, stats: project_stats(),
            lanes: vec![ProjectLane {
                task_id: k.clone(), title: "Shop dialog freezes".into(), agent: "claude".into(), status: ProjectTaskStatus::Done,
                spans: vec![ProjectSpan { start: 1797290000000, end: Some(1797291200000) }],
            }],
            outputs: project_task().outputs[..2].to_vec(),
        }),
        sample("ProjectCreateParams", ProjectCreateParams {
            name: "Shop and UI".into(), agent: "claude".into(), cwd: Some("/Users/me/game".into()), workspace: None, tint: Some(ProjectTint::Magenta),
            context: Some("Godot 4, C#.".into()), goal: Some("Make the shop shine".into()),
        }),
        sample("ProjectUpdateParams", ProjectUpdateParams { project_id: p.clone(), name: Some("Shop".into()), tint: Some(ProjectTint::Coral), cwd: Some("/Users/me/game2".into()), workspace: None, wakes: Some(false) }),
        sample("ProjectIdParams", ProjectIdParams { project_id: p.clone() }),
        sample("ProjectContextSetParams", ProjectContextSetParams { project_id: p.clone(), markdown: "Godot 4, C#.".into(), revision: 4 }),
        sample("ProjectTaskParams", ProjectTaskParams { project_id: p.clone(), task_id: k.clone() }),
        sample("ProjectTaskReplyParams", ProjectTaskReplyParams {
            project_id: p.clone(), task_id: k.clone(), text: Some("Use the new layout".into()),
            images: Some(vec![TeamImage { mime_type: Some("image/jpeg".into()), data: "/9j/4AAQ".into() }]),
            attachments: Some(vec![TeamAttachment { uri: "file:///Users/me/notes.md".into(), name: None, mime_type: None, size: None }]),
        }),
        sample("ProjectTaskStatusParams", ProjectTaskStatusParams { project_id: p.clone(), task_id: k.clone(), status: ProjectTaskStatus::ReadyForReview }),
        sample("ProjectTaskHandoffParams", ProjectTaskHandoffParams { project_id: p.clone(), task_id: k.clone(), to: "codex".into(), question: Some("Review it".into()), cwd: Some("/home/me/game".into()) }),
        sample("ProjectTaskWorktreeParams", ProjectTaskWorktreeParams { project_id: p.clone(), task_id: k, action: ProjectWorktreeAction::Merge, force: Some(true) }),
        sample("ProjectReportParams", ProjectReportParams { project_id: p, report_id: "r1".into() }),
    ]
}

fn queued_prompt() -> QueuedPrompt {
    QueuedPrompt { id: "claude:q7".into(), text: "Then update the changelog".into(), image_count: 1, file_count: 0, at: 1797299300000, prompt_id: Some("6f1c0c1e-3b1b-4a55-9b0e-0c7a2f6f7d10".into()) }
}

fn update_push() -> UpdatePush {
    UpdatePush { agent_id: "claude".into(), session_id: "s-claude-1".into(), epoch: "e-7f3a".into(), seq: 58 }
}

pub fn samples() -> Vec<(&'static str, Value)> {
    let mut all = vec![
        sample("UsageReport", usage_report()),
        sample("UsageQueryParams", UsageQueryParams { period: UsagePeriod::Today, agent: Some("claude".into()) }),
        sample("UsageBudgetParams", UsageBudgetParams { key: "claude:claude:5h".into(), mode: QuotaBudgetMode::Custom, usd: Some(35.5) }),
        sample("UsageBudgetResult", UsageBudgetResult { key: "claude:claude:5h".into(), mode: QuotaBudgetMode::Auto, usd: None }),
        sample("QuotaInfo", quota_info()),
        sample("QuotaPush", QuotaPush { agent_id: "claude".into(), quota: quota_info() }),
        sample("QuotaResult", QuotaResult { quota: Some(quota_info()), error: Some("claude /usage timed out".into()) }),
        sample("BoardSnapshot", board()),
        sample("TeamPush", TeamPush { board: BoardSnapshot { threads: vec![], done: vec![], done_today: 0, schedules: vec![], standing: BTreeMap::new(), ..board() } }),
        sample("TeamThreadResult", TeamThreadResult { thread: board_thread() }),
        sample("TeamScheduleResult", TeamScheduleResult { schedule: board_schedule() }),
        sample("TeamSettingsResult", TeamSettingsResult { auto_limit: 4, standing: BTreeMap::from([("agy".to_string(), "Push branches, never main.".to_string())]) }),
        sample("TeamStartParams", TeamStartParams { agent: "claude".into(), text: Some("Fix the save migration".into()), title: None, cwd: Some("/Users/me/game".into()), session_id: None }),
        sample("TeamSendParams", TeamSendParams {
            thread_id: "a1b2c3".into(), text: Some("Use the softer curve".into()),
            images: Some(vec![TeamImage { mime_type: Some("image/jpeg".into()), data: "/9j/4AAQ".into() }]),
            attachments: Some(vec![TeamAttachment { uri: "file:///Users/me/.leash/uploads/a.png".into(), name: Some("a.png".into()), mime_type: Some("image/png".into()), size: Some(5120) }]),
        }),
        sample("TeamHandOverParams", TeamHandOverParams {
            thread_id: "a1b2c3".into(), to: "codex".into(), question: Some("Review it".into()), cwd: Some("/home/me/game".into()), fresh: Some(true),
            images: None, attachments: Some(vec![TeamAttachment { uri: "file:///Users/me/notes.md".into(), name: None, mime_type: None, size: None }]),
        }),
        sample("TeamThreadParams", TeamThreadParams { thread_id: "a1b2c3".into() }),
        sample("TeamApproveParams", TeamApproveParams { thread_id: "a1b2c3".into(), to: Some("claude".into()), cwd: None }),
        sample("TeamRenameParams", TeamRenameParams { thread_id: "a1b2c3".into(), title: "Fix old saves".into() }),
        sample("TeamSettingsParams", TeamSettingsParams { auto_limit: Some(3), standing: Some(std::collections::HashMap::from([("codex".to_string(), "".to_string())])) }),
        sample("TeamScheduleParams", TeamScheduleParams {
            id: Some("sch1".into()), agent: Some("codex".into()), text: Some("Check CI".into()), time: Some("08:30".into()),
            days: Some(vec![0, 1, 2, 3, 4, 5, 6]), cwd: Some("/Users/me/game".into()), title: Some("".into()), enabled: Some(true),
        }),
        sample("TeamScheduleIdParams", TeamScheduleIdParams { id: "sch1".into() }),
        sample("BridgeInfo", BridgeInfo {
            bridge: BridgeHost {
                version: "0.9.3".into(), protocol_version: 1, hostname: "studio.local".into(), home: "/Users/me".into(), platform: "darwin".into(),
                multi_agent: true, team: true, usage: true, boot: "5f0c2a91b7d4".into(),
            },
            agents: vec![claude_agent(), agy_agent()],
            running: vec!["s-claude-1".into()],
            team: Some(BoardSnapshot { threads: vec![], done: vec![], done_today: 0, schedules: vec![], standing: BTreeMap::new(), ..board() }),
            projects: Some(projects_board()),
            workspaces: Some(vec![workspace_peer_summary()]),
            desk: true,
        }),
        sample("AgentsResult", AgentsResult { agents: vec![agy_agent(), codex_agent()] }),
        sample("AgentPush", AgentPush {
            agent_id: "codex".into(),
            agent: AgentSummary {
                id: "codex".into(), label: "Codex".into(), state: AgentState::Starting, error: None, name: None, image_input: false, home: "/home/me".into(),
                steering: false, turbo: false, btw: false, phone_use: false, undo: None, fork: false, can_update: false, update: None, quota: None, orchestrator: None,
            },
        }),
        sample("AgentFlagsPush", AgentFlagsPush { agent_id: "agy".into(), orchestrator: false }),
        sample("AgentUpdatePush", AgentUpdatePush {
            agent_id: "codex".into(),
            update: AgentUpdate { state: AgentUpdateStage::Failed, failure: Some(AgentUpdateFailure::CommandFailed), detail: Some("npm ERR! code EACCES".into()), version: None, previous_version: None, at: 1797299500000 },
        }),
        sample("AgentUpdateResult", AgentUpdateResult {
            update: AgentUpdate { state: AgentUpdateStage::Updating, failure: None, detail: None, version: None, previous_version: None, at: 1797299400000 },
            already_updating: false,
        }),
        sample("AgentParams", AgentParams { agent: Some("claude".into()) }),
        sample("OrchestratorParams", OrchestratorParams { agent: Some("agy".into()), enabled: true }),
        sample("OrchestratorResult", OrchestratorResult { orchestrator: true }),
        sample("OkResult", OkResult { ok: false }),
        sample("DeskPush", DeskPush { attended: true }),
        sample("SessionList", SessionList {
            sessions: vec![
                session_entry(),
                SessionEntry {
                    session_id: "s-agy-9".into(), agent: "agy".into(), cwd: None, title: None, updated_at: None, running: true, subagents: 2, loaded: false, pending: 0,
                    locked_by: Some("claude-desktop".into()), stop_reason: None, turn_ended_at: None, seen_at: None, marked_unread: true,
                    thread: Some(SessionThreadRef { id: "d4e5f6".into(), title: "Ship 1.2".into(), done: true, earlier: true }), project: None, workspace: None,
                },
            ],
            failed: vec!["codex".into()],
        }),
        sample("SessionCreatedPush", SessionCreatedPush { agent_id: "claude".into(), session_id: "s-claude-2".into(), cwd: Some("/Users/me/game".into()), workspace: Some(session_workspace_ref()) }),
        sample("SessionInfoPush", SessionInfoPush { agent_id: "claude".into(), session_id: "s-claude-1".into(), title: Some("Fix old saves".into()), updated_at: None }),
        sample("SessionFlagsPush", SessionFlagsPush { agent_id: "agy".into(), session_id: "s-agy-9".into(), auto_approve: true }),
        sample("SessionLockedPush", SessionLockedPush { agent_id: "claude".into(), session_id: "s-claude-1".into(), locked_by: "cli".into() }),
        sample("SessionUnlockedPush", SessionUnlockedPush { agent_id: "claude".into(), session_id: "s-claude-1".into() }),
        sample("SessionRewoundPush", SessionRewoundPush { agent_id: "claude".into(), session_id: "s-claude-1".into(), epoch: "e-7f3a".into(), last_seq: 42 }),
        sample("SessionRead", SessionRead { session_id: "s-claude-1".into(), seen_at: Some(1797299600000), marked_unread: false }),
        sample("ReadParams", ReadParams { session_id: "s-claude-1".into(), unread: Some(true) }),
        sample("DetachParams", DetachParams { session_id: "s-claude-1".into(), agent: Some("claude".into()) }),
        sample("AutoApproveParams", AutoApproveParams { session_id: "s-agy-9".into(), enabled: true, agent: Some("agy".into()) }),
        sample("AutoApproveResult", AutoApproveResult { auto_approve: true }),
        sample("NoticedParams", NoticedParams { key: None, agent: Some("claude".into()), session_id: Some("s-claude-1".into()), turn_end: Some(true) }),
        sample("AttachParams", AttachParams {
            session_id: "s-claude-1".into(), since_seq: Some(41), epoch: Some("e-7f3a".into()), cwd: Some("/Users/me/game".into()),
            paged: Some(true), page_bytes: None, outbox: Some(vec!["p-1".into(), "p-2".into()]), agent: Some("claude".into()),
        }),
        sample("AttachResult", AttachResult {
            session_id: "s-claude-1".into(), cwd: Some("/Users/me/game".into()), epoch: "e-7f3a".into(), last_seq: 57, reset: true,
            running: true, subagents: 1, last_stop_reason: None, turn_started_at: Some(1797299100000), bytes_per_token: 3.6,
            title: Some("Fix the save migration".into()), auto_approve: false, phone_use: true, extensions: vec!["team".into()],
            queue: vec![queued_prompt()], has_more: Some(true), oldest_cursor: Some(12), cache: None,
            outbox: Some(vec![PromptStatus { id: "p-1".into(), state: PromptState::Unsure }, PromptStatus { id: "p-2".into(), state: PromptState::Unknown }]),
        }),
        sample("PromptStatus", PromptStatus { id: "p-1".into(), state: PromptState::Dropped }),
        sample("PromptBasis", PromptBasis { epoch: "e-7f3a".into(), seq: 57 }),
        sample("UnsendParams", UnsendParams { session_id: "s-claude-1".into(), id: "p-1".into(), agent: Some("claude".into()) }),
        sample("UnsendResult", UnsendResult { state: PromptState::Running }),
        sample("BulkPush", BulkPush { bytes: 3145728 }),
        sample("PromptCache", prompt_cache()),
        sample("PromptCachePush", PromptCachePush { agent_id: "claude".into(), session_id: "s-claude-1".into(), cache: Some(prompt_cache()) }),
        sample("HistoryParams", HistoryParams { session_id: "s-claude-1".into(), before: 12, max_bytes: Some(262144), epoch: Some("e-7f3a".into()), agent: Some("claude".into()) }),
        sample("HistoryResult", HistoryResult { session_id: "s-claude-1".into(), epoch: "e-7f3a".into(), has_more: false, oldest_cursor: None }),
        sample("UpdatePush", update_push()),
        sample("TurnPush", TurnPush {
            agent_id: "claude".into(), session_id: "s-claude-1".into(), running: false, subagents: 0, stop_reason: Some("end_turn".into()),
            started_at: None, turn_ended_at: Some(1797299400000), bytes_per_token: 3.6,
        }),
        sample("QueuePush", QueuePush { agent_id: "claude".into(), session_id: "s-claude-1".into(), items: vec![queued_prompt()] }),
        sample("PromptParams", PromptParams { session_id: "s-claude-1".into(), id: "p-1".into(), after: Some(PromptBasis { epoch: "e-7f3a".into(), seq: 57 }), steer: Some(true), agent: Some("claude".into()) }),
        sample("PromptHandling", PromptHandling { outcome: PromptOutcome::QueuedToSteer, id: Some("claude:q7".into()), state: None }),
        sample("ContinueParams", ContinueParams { session_id: "s-claude-1".into(), agent: Some("claude".into()) }),
        sample("CancelParams", CancelParams { session_id: "s-claude-1".into(), turn_started_at: Some(1797299100000), agent: None }),
        sample("UnqueueParams", UnqueueParams { session_id: "s-claude-1".into(), id: "claude:q7".into(), agent: Some("claude".into()) }),
        sample("UnqueueResult", UnqueueResult { id: "claude:q7".into() }),
        sample("RequeueParams", RequeueParams { session_id: "s-claude-1".into(), id: Some("claude:q7".into()), index: Some(0), agent: Some("claude".into()) }),
        sample("RequeueResult", RequeueResult { id: "claude:q7".into(), index: 0 }),
        sample("AgentRequest", AgentRequest {
            agent_id: "claude".into(), key: "claude:r3".into(), method: RequestMethod::Permission, session_id: "s-claude-1".into(),
            subagent: Some(RequestSubagent { session_id: "s-claude-sub-1".into(), title: Some("Search the save code".into()), description: Some("Explore".into()) }),
            created_at: 1797299200000,
        }),
        sample("ResolvedPush", ResolvedPush { key: "claude:r3".into(), session_id: "s-claude-1".into(), reason: ResolveReason::AgentExited }),
        sample("ErrorPush", ErrorPush { problem: FrameProblem::UnknownOp, unknown_op: Some("nope".into()) }),
        sample("QuotaParams", QuotaParams { force: Some(true), agent: Some("claude".into()) }),
        sample("MediaParams", MediaParams { session_id: "s-claude-1".into(), media_ref: "m_3".into(), offset: Some(131072), agent: Some("claude".into()) }),
        sample("MediaChunk", MediaChunk { media_ref: "m_3".into(), mime_type: "image/png".into(), offset: 131072, total: 180224, data: "iVBORw0KGgo=".into() }),
        sample("BrowseParams", BrowseParams { path: Some("/Users/me/game".into()), session_id: Some("s-claude-1".into()), agent: Some("claude".into()) }),
        sample("BrowseResult", BrowseResult {
            path: "/Users/me/game".into(), parent: Some("/Users/me".into()), is_git: true, dirs: vec!["Assets".into(), "src".into()], files: vec!["README.md".into()],
        }),
        sample("ReadFileParams", ReadFileParams {
            path: "docs/flow.png".into(), session_id: Some("s-claude-1".into()), max_bytes: Some(33554432), mode: Some(ReadFileMode::Base64), agent: Some("claude".into()),
        }),
        sample("FileText", FileText { path: "/Users/me/game/README.md".into(), size: 2048, truncated: false, binary: false, text: Some("# Game\n".into()) }),
        sample("FileData", FileData { path: "/Users/me/game/docs/flow.png".into(), size: 3, mime_type: "image/png".into(), binary: true, data: "CQgH".into() }),
        sample("ReadFileChunkParams", ReadFileChunkParams {
            path: "build/game.zip".into(), session_id: Some("s-claude-1".into()), offset: Some(1048576), length: Some(1048576), agent: Some("claude".into()),
        }),
        sample("FileChunk", FileChunk {
            path: "/Users/me/game/build/game.zip".into(), size: 1048579, offset: 1048576, bytes: 3, eof: true, mime_type: "application/zip".into(), binary: false, data: "CQgH".into(),
        }),
        sample("UploadParams", UploadParams { session_id: Some("s-claude-1".into()), name: Some("notes.txt".into()), data: "aGk=".into(), agent: Some("claude".into()) }),
        sample("UploadResult", UploadResult {
            path: "/Users/me/.leash/uploads/s-claude-1/notes.txt".into(), uri: "file:///Users/me/.leash/uploads/s-claude-1/notes.txt".into(),
            name: "notes.txt".into(), size: 2, mime_type: "text/plain".into(),
        }),
        sample("ShellParams", ShellParams { session_id: "s-claude-1".into(), id: "p-3".into(), command: "git status".into(), agent: Some("claude".into()) }),
        sample("ShellResult", ShellResult { exit_code: Some(1), timed_out: false, truncated: true, prompted: true }),
        sample("ShellPush", ShellPush { agent_id: "claude".into(), session_id: "s-claude-1".into(), running: true }),
        sample("BtwParams", BtwParams { session_id: "s-claude-1".into(), question: "Which file holds the save format?".into(), agent: Some("claude".into()) }),
        sample("BtwAnswer", BtwAnswer { text: "src/save/format.rs".into(), duration_ms: 4200, model: Some("claude-sonnet-4".into()) }),
        sample("AgentLogResult", AgentLogResult { lines: vec!["[acp] ready".into(), "warning: slow start".into()] }),
        sample("UsageChangedPush", UsageChangedPush {}),
        sample("NotificationPush", NotificationPush { agent_id: "agy".into(), method: "_agy/status".into() }),
        sample("BridgeNotice", BridgeNotice { notice: NoticeKind::PromptFailed, severity: NoticeSeverity::Error, description: Some("model overloaded".into()), compaction: None }),
        sample("ContextCompaction", ContextCompaction {
            cause: CompactionCause::Idle, at: 1797299500000, before_tokens: Some(372000), after_tokens: Some(19000), tool_call_id: "c-1".into(),
        }),
        sample("UndoPreviewParams", UndoPreviewParams { session_id: "s-claude-1".into(), seq: Some(40), message_id: Some("u-7".into()), user_index: Some(3), agent: Some("claude".into()) }),
        sample("UndoParams", UndoParams {
            session_id: "s-claude-1".into(), seq: Some(40), message_id: None, user_index: Some(3), revert_files: true, agent: Some("claude".into()),
        }),
        sample("UndoPreview", UndoPreview {
            plan: Some(UndoPlan {
                mode: UndoKind::Rewind, prompt_text: "Fix the save migration".into(), turn_index: 3, turns_removed: 2, can_revert_files: false,
                changed_file_count: 0, changed_files: vec![], head_changed: false, file_revert_unavailable: Some(FileRevertUnavailable::NotGit),
            }),
            unavailable: None,
        }),
        sample("UndoResult", UndoResult {
            mode: UndoKind::NewSession, session_id: "s-claude-1".into(), new_session_id: Some("s-claude-3".into()), epoch: None, last_seq: None,
            prompt_text: "Fix the save migration".into(), files_reverted: true, reverted_file_count: 2,
        }),
        sample("ForkParams", ForkParams { session_id: "s-claude-1".into(), seq: None, message_id: Some("m-9".into()), agent: Some("claude".into()) }),
        sample("ForkResult", ForkResult { session_id: "s-claude-4".into(), parent_session_id: "s-claude-1".into(), cwd: "/Users/me/game".into() }),
        sample("PhoneRequestPush", PhoneRequestPush {
            id: "9b2c".into(), body: "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\"}".into(),
            headers: [("Accept".to_string(), "application/json, text/event-stream".to_string())].into_iter().collect(), timeout_ms: 30000,
        }),
        sample("PhoneResponse", PhoneResponse {
            id: "9b2c".into(), status: Some(200), headers: Some([("content-type".to_string(), "application/json".to_string())].into_iter().collect()),
            body: Some("{}".into()), error: None,
        }),
        sample("PhoneRelayFrame", PhoneRelayFrame { available: true }),
        sample("PresenceFrame", PresenceFrame { visible: true, desk: Some(false), why: Some("locked".into()) }),
        sample("LinkPathPush", LinkPathPush { kind: LinkPathKind::Relayed, relay: Some("tok".into()) }),
        sample("WorkspaceAnnounceFrame", {
            let p = workspace_peer_summary();
            WorkspaceAnnounceFrame {
                enabled: true, peer_id: p.peer_id, name: p.name, platform: p.platform,
                home: p.home, roots: p.roots, mcp_servers: p.mcp_servers, skills: p.skills,
                abilities: Some(vec![WorkspaceAbility::Tools, WorkspaceAbility::BackgroundCommands, WorkspaceAbility::ProjectContext, WorkspaceAbility::SameComputer]),
            }
        }),
        sample("WorkspacesPush", WorkspacesPush { peers: vec![workspace_peer_summary()] }),
        sample("WorkspaceRequestPush", WorkspaceRequestPush {
            id: "ws-req-1".into(), kind: WorkspaceRequestKind::WorkspaceTool,
            root: Some("D:\\Projects\\Leash".into()),
            payload: to_value(&workspace_read_payload()).to_json(),
            timeout_ms: 60000,
        }),
        sample("WorkspaceResponseFrame", WorkspaceResponseFrame {
            id: "ws-req-1".into(), ok: true, payload: Some("{\"text\":\"# Leash\\n\",\"lines\":1,\"totalLines\":1,\"more\":false}".into()), error: None,
        }),
        sample("WorkspaceCancelPush", WorkspaceCancelPush { id: "ws-req-1".into() }),
        sample("SessionWorkspaceRef", session_workspace_ref()),
        sample("LeashMeta", leash_meta()),
        sample("CallProblem", CallProblem {
            kind: CallFailure::AgentNotReady, agent: Some("codex".into()),
            agent_problem: Some(AgentProblem { kind: AgentProblemKind::Exited, code: Some(1), signal: None, detail: Some("panic: config".into()), install: None }),
            holder: Some(LockHolder { entrypoint: Some("cli".into()), pid: Some(4242) }), feature: Some(AgentFeature::ForkMidway),
            rewind: Some(RewindRefusal::BackgroundWork), size: Some(40_000_000), limit: Some(33_554_432),
            path: Some("/Users/me/game/build".into()), io: Some("EACCES".into()),
            command: Some("npm run watch".into()),
        }),
    ];
    all.extend(project_samples());
    all.extend(workspace_tool_samples());
    all
}

fn workspace_read_payload() -> WorkspaceToolPayload {
    WorkspaceToolPayload {
        tool: WorkspaceToolKind::Read,
        read: Some(WorkspaceReadArgs { file_path: "README.md".into(), offset: 1, limit: 2000, max_bytes: 100_000 }),
        write: None, edit: None, glob: None, grep: None, bash: None, command: None, conversation: None,
    }
}

/// The payload carries one tool's arguments; the sample sets all of them, so that each type is held to its copy.
fn workspace_tool_samples() -> Vec<(&'static str, Value)> {
    vec![
        sample("WorkspaceToolPayload", WorkspaceToolPayload {
            tool: WorkspaceToolKind::Bash,
            write: Some(WorkspaceWriteArgs { file_path: "notes/a.txt".into(), content: "hello\n".into() }),
            edit: Some(WorkspaceEditArgs { file_path: "D:\\Projects\\Leash\\a.rs".into(), old_string: "old".into(), new_string: "new".into(), replace_all: true }),
            glob: Some(WorkspaceGlobArgs { pattern: "**/*.kt".into(), path: Some("android".into()), limit: 100 }),
            grep: Some(WorkspaceGrepArgs {
                pattern: "fun \\w+".into(), path: Some("android".into()), globs: vec!["*.kt".into(), "!build/**".into()], mode: WorkspaceGrepMode::Content,
                ignore_case: true, multiline: false, only_matching: false, before: 1, after: 2, skip: 0, limit: 250, max_bytes: 100_000,
            }),
            bash: Some(WorkspaceBashArgs { command: "gradlew test".into(), timeout_ms: 120_000, max_bytes: 30_000, background: true }),
            command: Some(WorkspaceCommandArgs { id: "9f2c4e6a8b0d1f35".into(), wait_ms: 60_000, max_bytes: 8_000 }),
            conversation: Some("claude:sess-1".into()),
            ..workspace_read_payload()
        }),
        sample("WorkspaceReadResult", WorkspaceReadResult {
            text: "# Leash\n\nAn agent client".into(), lines: 3, total_lines: Some(9), more: true,
            image: Some(WorkspaceImage { mime_type: "image/png".into(), data: "iVBORw0KGgo=".into() }),
        }),
        sample("WorkspaceChangeResult", WorkspaceChangeResult { created: false, replaced: 2, warning: Some("the old copy could not be removed".into()) }),
        sample("WorkspaceGlobResult", WorkspaceGlobResult { files: vec!["src/Main.kt".into()], more: true, unfinished: false }),
        sample("WorkspaceGrepResult", WorkspaceGrepResult {
            lines: vec![WorkspaceGrepLine { file: "src/Main.kt".into(), line: 12, text: "fun main() {".into(), matched: true }],
            files: vec![WorkspaceGrepFile { file: "src/Main.kt".into(), count: 1 }], more: false, too_large: 1, unfinished: false,
        }),
        sample("WorkspaceBashResult", WorkspaceBashResult {
            output: "start".into(), tail: Some("end".into()), left_out: 4096, exit_code: Some(-1), timed_out: false,
        }),
        sample("WorkspaceCommandState", WorkspaceCommandState {
            id: "9f2c4e6a8b0d1f35".into(), output_file: "C:\\Users\\me\\.leash\\commands\\9f2c4e6a8b0d1f35.txt".into(), running: false, exit_code: Some(1),
            timed_out: false, stopped: false, run_ms: 95_000, lines: 412, tail: "BUILD FAILED\n".into(), left_out: 0,
        }),
        sample("WorkspaceContextArgs", WorkspaceContextArgs { instructions: WorkspaceInstructionSet::Claude, max_file_chars: 40_000, max_chars: 100_000 }),
        sample("WorkspaceSameComputerArgs", WorkspaceSameComputerArgs { id: "0123456789abcdef0123456789abcdef".into() }),
        sample("WorkspaceSameComputerResult", WorkspaceSameComputerResult { word: "fedcba9876543210".repeat(4) }),
        sample("WorkspaceContext", WorkspaceContext {
            root: "D:\\Projects\\Leash".into(), system: "Windows 11 10.0".into(), shell: WorkspaceShellKind::PowerShell, shell_program: "powershell.exe".into(),
            git: Some(WorkspaceGitState { branch: Some("main".into()), status: Some(vec![" M README.md".into()]), more_status: 3, commits: vec!["12313f39 feat: more".into()] }),
            files: vec![WorkspaceInstructionFile {
                path: "D:\\Projects\\Leash\\.claude\\rules\\kotlin.md".into(), scope: WorkspaceInstructionScope::Project, text: "Use tabs.".into(), cut: true,
                only_for: Some("android/**".into()),
            }],
            omitted: vec!["D:\\Projects\\Leash\\CLAUDE.local.md".into()],
        }),
    ]
}

/// Every field set, so the apps' hand-written reader is held to the generated decoder on each.
fn leash_meta() -> LeashMeta {
    LeashMeta {
        synthetic: Some(true), shell: Some(true), history_truncated: Some(true), subagent: Some("s-claude-sub-1".into()), client_id: Some("3".into()), prompt_id: Some("p-1".into()),
        tool: Some(ToolNote { edited_path: Some("/Users/me/game/src/save.rs".into()), adds: 12, dels: 3, created: false, commit: true }),
        project: Some(ProjectNote {
            kind: ProjectNoteKind::Events,
            events: Some(vec![
                ProjectEvent { task_id: "k7m2".into(), title: "Shop dialog freezes".into(), status: ProjectTaskStatus::WaitingOnYou, reason: Some(ProjectWaitReason::Failed) },
                ProjectEvent { task_id: "p9q4".into(), title: "Balance the first boss".into(), status: ProjectTaskStatus::Done, reason: None },
            ]),
        }),
    }
}

#[test]
fn leash_meta_is_written_as_serde_writes_it() {
    for m in [leash_meta(), LeashMeta::synthetic(), LeashMeta { tool: Some(ToolNote::default()), ..Default::default() }, LeashMeta::default()] {
        assert_eq!(m.to_value().to_json(), to_value(&m).to_json(), "same keys in the same order");
    }
    // merged into an update: the agent's own _meta keys and the bridge's earlier ones stay where they were
    let u = json::parse(r#"{"sessionUpdate":"tool_call","toolCallId":"t","_meta":{"claudeCode":{"x":1},"leash":{"subagent":"c1"}}}"#).unwrap();
    let note = ToolNote { edited_path: None, adds: 2, dels: 0, created: true, commit: false };
    let out = LeashMeta { tool: Some(note), ..Default::default() }.merged_into(u);
    assert_eq!(out.to_json(), r#"{"sessionUpdate":"tool_call","toolCallId":"t","_meta":{"claudeCode":{"x":1},"leash":{"subagent":"c1","tool":{"adds":2,"dels":0,"created":true,"commit":false}}}}"#);
    let bare = LeashMeta { subagent: Some("c2".into()), ..Default::default() }.merged_into(json::parse(r#"{"sessionUpdate":"plan"}"#).unwrap());
    assert_eq!(bare.to_json(), r#"{"sessionUpdate":"plan","_meta":{"leash":{"subagent":"c2"}}}"#);
    let read: LeashMeta = from_value(out.get("_meta").get("leash")).unwrap();
    assert_eq!(read.subagent.as_deref(), Some("c1"));
    assert!(from_value::<LeashMeta>(&json::parse(r#"{"synthetic":"yes"}"#).unwrap()).is_err(), "a flag");
    assert!(from_value::<ToolNote>(&json::parse(r#"{"adds":1,"dels":0,"created":false}"#).unwrap()).is_err(), "commit is required");
}

#[test]
fn a_bridge_error_names_its_kind_and_an_agents_does_not() {
    let e = crate::acp::RpcError::of(-32007, CallProblem { size: Some(40), limit: Some(32), ..CallFailure::FileTooLarge.into() }, "file too large");
    assert_eq!(e.to_json().to_json(), r#"{"code":-32007,"message":"file too large","problem":{"kind":"fileTooLarge","size":40,"limit":32}}"#);
    let agent = crate::acp::RpcError::from_json(&json::parse(r#"{"code":-32000,"message":"overloaded","data":{"kind":"x"},"problem":{"kind":"timedOut"}}"#).unwrap());
    assert_eq!(agent.problem, None, "only the bridge's own errors carry a problem");
    assert_eq!(agent.to_json().to_json(), r#"{"code":-32000,"message":"overloaded","data":{"kind":"x"}}"#);
    let u = CallProblem::unsupported("codex", AgentFeature::Steering);
    assert_eq!(to_value(&u).to_json(), r#"{"kind":"unsupported","agent":"codex","feature":"steering"}"#);
}

#[test]
fn shared_protocol_fixtures_match_the_types() {
    let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("../fixtures/protocol");
    let regen = std::env::var("LEASH_REGEN_FIXTURES").as_deref() == Ok("1");
    let samples = samples();
    if regen { std::fs::create_dir_all(&dir).unwrap(); }
    for (name, want) in &samples {
        let path = dir.join(format!("{}.json", name));
        if regen {
            std::fs::write(&path, want.to_json_pretty() + "\n").unwrap();
        } else {
            let text = std::fs::read_to_string(&path).unwrap_or_else(|e| panic!("{}: {} (LEASH_REGEN_FIXTURES=1 cargo test protocol::)", path.display(), e));
            crate::golden::same(&json::parse(&text).expect("fixture json"), want, &format!("fixtures/protocol/{}.json (LEASH_REGEN_FIXTURES=1 cargo test protocol::)", name));
        }
    }
    // every fixture is a type's sample: the apps' tests decode each file by its name
    for e in std::fs::read_dir(&dir).unwrap() {
        let name = e.unwrap().file_name().to_string_lossy().to_string();
        let Some(ty) = name.strip_suffix(".json") else { continue };
        assert!(samples.iter().any(|(n, _)| *n == ty), "fixtures/protocol/{} is no protocol type's sample", name);
    }
}

#[test]
fn absent_options_are_left_out_not_null() {
    let v = to_value(&QuotaResult { quota: None, error: None });
    assert_eq!(v.to_json(), "{}");
    let p = push("quota", &QuotaPush { agent_id: "agy".into(), quota: QuotaInfo { plan_tier: None, pools: vec![], fetched_at: 5 } });
    assert_eq!(p.to_json(), r#"{"op":"quota","agentId":"agy","quota":{"pools":[],"fetchedAt":5}}"#);
}

#[test]
fn params_are_read_strictly() {
    let ok: UsageBudgetParams = from_value(&json::parse(r#"{"key":"k","mode":"custom","usd":20,"extra":1}"#).unwrap()).unwrap();
    assert_eq!(ok.usd, Some(20.0));
    assert!(from_value::<UsageBudgetParams>(&json::parse(r#"{"key":"k"}"#).unwrap()).is_err(), "mode is required");
    assert!(from_value::<UsageBudgetParams>(&json::parse(r#"{"key":"k","mode":"reset"}"#).unwrap()).is_err(), "unknown mode");
    assert!(from_value::<UsageQueryParams>(&json::parse(r#"{"period":"week"}"#).unwrap()).is_err(), "unknown period");
    assert!(from_value::<TeamSettingsParams>(&json::parse(r#"{"autoLimit":2.5}"#).unwrap()).is_err(), "a whole number");
    assert!(from_value::<TeamSettingsParams>(&json::parse(r#"{"standing":{"agy":7}}"#).unwrap()).is_err(), "standing instructions are text");
    assert!(from_value::<TeamHandOverParams>(&json::parse(r#"{"threadId":"t"}"#).unwrap()).is_err(), "to is required");
    assert!(from_value::<AutoApproveParams>(&json::parse(r#"{"sessionId":"s"}"#).unwrap()).is_err(), "enabled is required");
    assert!(from_value::<ReadParams>(&json::parse(r#"{"unread":true}"#).unwrap()).is_err(), "sessionId is required");
    assert!(from_value::<AgentUpdate>(&json::parse(r#"{"state":"done","at":1}"#).unwrap()).is_err(), "unknown stage");
}

#[test]
fn the_update_frame_is_the_push_with_its_content() {
    let update = json::parse(r#"{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Hi"}}"#).unwrap();
    let mut want = push("update", &update_push());
    want.set("update", update.clone());
    assert_eq!(update_push().frame(update).to_json(), want.to_json(), "same keys in the same order");
}

#[test]
fn conversation_params_are_read_strictly() {
    let p: AttachParams = from_value(&json::parse(r#"{"sessionId":"s","cwd":"/x","mcpServers":[],"sinceSeq":0}"#).unwrap()).unwrap();
    assert_eq!((p.since_seq, p.paged), (Some(0), None), "session/load's ACP params attach from the start");
    assert!(from_value::<AttachParams>(&json::parse(r#"{"sessionId":"s","sinceSeq":1.5}"#).unwrap()).is_err(), "a whole seq");
    assert!(from_value::<AttachParams>(&json::parse(r#"{"sinceSeq":3}"#).unwrap()).is_err(), "sessionId is required");
    assert!(from_value::<HistoryParams>(&json::parse(r#"{"sessionId":"s"}"#).unwrap()).is_err(), "before is required");
    assert!(from_value::<UnqueueParams>(&json::parse(r#"{"sessionId":"s","id":7}"#).unwrap()).is_err(), "a queue id is text");
    assert!(from_value::<PromptParams>(&json::parse(r#"{"sessionId":"s","steer":"yes"}"#).unwrap()).is_err(), "steer is a flag");
    let p: PromptParams = from_value(&json::parse(r#"{"sessionId":"s","id":"p-1","prompt":[{"type":"text","text":"hi"}]}"#).unwrap()).unwrap();
    assert_eq!(p.steer, None, "the prompt blocks are not a field");
    assert!(from_value::<PromptParams>(&json::parse(r#"{"sessionId":"s","prompt":[]}"#).unwrap()).is_err(), "id is required");
}

#[test]
fn file_and_undo_params_are_read_strictly() {
    assert!(from_value::<MediaParams>(&json::parse(r#"{"sessionId":"s","ref":"m","offset":-1}"#).unwrap()).is_err(), "a non-negative offset");
    assert!(from_value::<ReadFileParams>(&json::parse(r#"{"path":"a","mode":"hex"}"#).unwrap()).is_err(), "unknown mode");
    assert!(from_value::<UndoParams>(&json::parse(r#"{"sessionId":"s","userIndex":1}"#).unwrap()).is_err(), "revertFiles is required");
    assert!(from_value::<ShellParams>(&json::parse(r#"{"sessionId":"s","id":"p-1"}"#).unwrap()).is_err(), "command is required");
    assert!(from_value::<ShellParams>(&json::parse(r#"{"sessionId":"s","command":"ls"}"#).unwrap()).is_err(), "id is required");
    let p: PresenceFrame = from_value(&json::parse(r#"{"op":"presence","visible":false}"#).unwrap()).unwrap();
    assert_eq!((p.visible, p.desk), (false, None));
}

#[test]
fn a_notice_is_a_log_update_with_its_kind() {
    let n = BridgeNotice { notice: NoticeKind::HistoryTruncated, severity: NoticeSeverity::Info, description: None, compaction: None };
    let u = n.update(obj! { "leash" => obj! { "synthetic" => true } });
    assert_eq!(u.to_json(), r#"{"sessionUpdate":"notice","notice":"historyTruncated","severity":"info","_meta":{"leash":{"synthetic":true}}}"#);
}
