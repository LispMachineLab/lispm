# Local application bundles · schema 1

A .lapp is a directory. This minimum example has Info.json and Contents/main.el. The entry runs only after explicit authorization.

~~~json
{"schema":1,"id":"org.example.hello","name":"Hello","version":"1.0.0","runtime":"elisp","entry":"Contents/main.el"}
~~~

~~~elisp
(pop-to-buffer (get-buffer-create "*Hello*"))
(lispm-lapp-attach)
(insert "Hello from LispM")
~~~

Use reverse-domain lowercase identifiers of two to eight segments, each starting with a letter and then letters, digits or hyphens. Up to 100 characters total. Use three numeric version components, a printable name up to 64 characters and a regular entry file below Contents. Optional Resources/icon.svg, Localizations, Plugins, Frameworks, agent assets and libraries are copied as data. This release uses the desktop's existing generic icon and never loads plugins or frameworks automatically.

| Field | Meaning |
|---|---|
| runtime | elisp or hybrid loads .el only on open. native runs an executable directly. sbcl uses sbcl --script. |
| platforms, architectures | Optional lists of sys.platform and platform.machine names, for example ["darwin"] and ["arm64"]. |
| minSDK | 1. Other values are rejected. |
| dependencies | Installed app IDs. Validate recursively on install and launch. No installation or auto-launch of dependencies. |
| capabilities | Requested labels displayed in the trust prompt. No sandbox. |
| extensions | Lowercase suffixes without dots for the explicit M-x lispm-lapp-open-file chooser. No system associations changed. |
| workload, cost | Default foreground and one credit. Cost is 1–16. See architecture for classes. |
| cpuSeconds | Optional 1–86400 on independent apps. Inherited POSIX CPU limit per process, including the supervising child. |
| recovery | Main entry accepts never only. |
| services | Optional array of up to eight native or sbcl children tied to an independent main process. |

A service object can be `{"name":"index","runtime":"native","entry":"Contents/index","idempotent":true,"recovery":"on-failure","heartbeatSeconds":15}`. Service names must be unique. On-failure retries require an explicit idempotency declaration. Services without a policy are never replayed. If configured, update the file at LISPM_HEARTBEAT more frequently than the interval (1–3600 seconds). Missing updates cause termination and count as failure. The application must implement its own side-effect deduplication.

## Layout and management

LISPM_APP_HOME defaults to ~/.lispm/user. Applications holds code, Application Support/ID holds data, Preferences and Frameworks are reserved, Caches holds the registry and checkpoints, Logs holds bounded journals and Trash holds old bundles. The helpers never create Documents or Downloads. The index is rebuilt from top-level .lapp directories. Notifications cover direct changes. Refresh explicitly after nested edits. Duplicate IDs are reported and only the first sorted valid entry is indexed. Keep IDs and names unique.

From the source root run `python3 -I runtime/launch/lapp.py ACTION [TARGET]`. install, update and validate take a directory. prepare, rollback, uninstall and status take an ID. discover and repair rebuild the index and finish interrupted swaps. Updates require the same ID. Move a manually copied app to ID.lapp before updating it. Uninstall moves code to Trash. Rollback copies the latest matching saved version, including after uninstall. Data is never versioned or rolled back. Clear obsolete Trash copies manually after checking them. There is no archive extractor.

The helper validates regular files, rejects symlinks, multiply linked files, privileged bits, traversal, special nodes, incompatible systems and duplicate JSON keys. Limits are 32 KiB per manifest, 4096 entries, 32 levels, 128 MiB per bundle, 1024 discoveries. A local registry lock serializes changes. Staging is digest-checked before renames. A durable intent file allows repair after interruption between two renames. The directory may be briefly absent. Keep these directories on one filesystem. File fsync does not guarantee directory durability through power loss.

## Trust

Treat all bundles as programs with full user access. Discovery validates metadata without executing code. The interactive launcher requests confirmation and rechecks the digest and location. The independent child verifies the authorized digest again. For trusted automation only, `run ID DIGEST [ARGS...]` runs an independent app after checking the digest reported by prepare. A digest identifies contents, not a publisher. Keep bundle and state directories private and stable. This is not protection against another process editing files concurrently with execution, malicious native code or Elisp. In-process code can affect the whole desktop. Do not open untrusted applications.
