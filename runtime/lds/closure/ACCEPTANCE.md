# Engineering review only
Baseline e2752d30f94caabe7b3a7eaed2c09ab533afe8ae. No freeze or stable approval. Results are incremental, with focused reruns, not a complete rerun after packaging.

- PASS RMR 14/14 and native RMR 20/20, Finder 17/17, Stickies 16/16, Apps 13/13, adapter 4/4, batch application operations, private host recovery, frame model, saturation and 60.001 second batch suspension.
- ENVIRONMENT-BLOCKED 17 filesystem cases (2 lifecycle, 7 IPC, 4 LDS, 4 desktop), application, session and host listeners. Unix bind EPERM. SBCL 111 tests with 1845 checks and two bind errors. Emacs 66/67, agent socket reconnect failed without listener. Full validator exited nonzero.
- FAIL initial mixed soak tool invocation. See STABILITY-REPORT.
- UNVERIFIED production desktop acceptance, zero startup flashes, settings UI synchronization, long-term memory and shutdown cleanup. NS probe aborted, no screenshot pass.
- NOT-RUN 1, 6 and 24 hour endurance.
