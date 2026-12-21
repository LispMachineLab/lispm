# Application independence matrix
"Independent" here indicates ownership; native rendering and input are not yet verified. Do not infer a graphical pass from batch tests.

| Application | Retained-mode runtime | State/coverage |
|---|---|---|
| Finder | Viewer, original lispm-finder | Navigation, history, selection and explicit installed .lapp handoff. Original integrated Finder hooks/menu parity still primary dependent. |
| Stickies | Shared host + original adapters | Batch open/edit/save, fresh explicit reopen after crash verified. Native note input unverified. |
| File chooser | Shared host | Existing chooser and lapp-open-file through explicit org.lispm.chooser; native prompts and file editing unverified. Primary uses normal editor file chooser. |
| .lapp Elisp/Hybrid | Shared Emacs, original loader, native frame | Four runtime fixture coverage in batch; authorization preserved. Shared host can stall on cooperative Lisp. |
| .lapp SBCL/Native | Existing RMR exec and loader | Separate processes with ownership, cancel and task tracking. No generic retained replication of their windows. |
| Application Launcher | Viewer/primary M-x iv-application-open | Installed IDs and explicit built-ins, async handoff; full original desktop launcher/menu routing remains incomplete. |
| App Manager | Explicit M-x iv-app-manager requests org.lispm.settings-apps | Uses original Apps control panel; logical registration/close. Native integration experimental; existing desktop command unchanged pending acceptance. |
| System Settings | Original primary | Global preferences, auth, startup, theme, editor and application integration still need ownership/parity validation; no independent general settings service. |
| System menu/Desktop operations | Viewer local navigation, independent session control; otherwise original primary | Explicit M-x iv-editor-open, iv-system-shutdown, iv-session-status. Global system menu, arbitrary desktop commands and app windows still primary-dependent. |
| Optional applications | Original runtime | Browser, chat/agents, terminal, ERC, EMMS/media, games, tools etc. have not been extracted or independently exercised; preserve behavior and original paths. |
| Editor, buffers, modes/extensions | Primary Emacs | Intentionally editor-owned. Reopen on explicit request. Crash can lose unsaved edits; Emacs recovery mechanisms remain. |

Do not claim full application-platform independence: native app frame routing, global settings, system menu and optional application audit remain open. User data is not moved. No new application format.
