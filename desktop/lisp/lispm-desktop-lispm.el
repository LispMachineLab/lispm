;;; lispm-desktop-lispm.el --- LispM agents, built into the editor  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  Ryan.K

;; Author: Ryan.K
;; URL: https://github.com/LispMachineLab/lispm-desktop
;; SPDX-License-Identifier: AGPL-3.0-or-later

;; This file is not part of GNU Emacs.

;; This program is free software; you can redistribute it and/or modify
;; it under the terms of the GNU Affero General Public License as published
;; by the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU Affero General Public License for more details.

;; You should have received a copy of the GNU Affero General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; LispM runs agents inside Emacs rather than as CLIs in terminals.  You
;; talk to one in a chat buffer laid out like Claude Code's; its session is
;; stored as an org document out of sight (/transcript shows it).  This
;; module makes it one of the editor's agents, built in
;; (`lispm-agents-define'), so it works as the others do:
;;
;; - C-c a l (and l in the agents sidebar) starts a LispM agent at the
;;   current project root; C-u C-c a l asks for its role;
;; - its sessions join the session list (C-c a s) and the agents sidebar,
;;   grouped by project, and resume from there;
;; - C-c a r puts a reference to the region into its input, as for any
;;   running agent;
;; - its chats are laid out as terminals, on the left of the main area,
;;   with the files they open on the right.
;;
;; LispM's terminal, LispM Agent's lispm-terminal.el, the sessions, a
;; listener and a who line, used from the keyboard, is the desktop's
;; Focus Mode: in the Application menu under Hide Desktop, in the LispM
;; bar, and on C-c T; LispM enters it too when asked to.  It is entered at
;; once, in a frame of its own over the desktop, a new one on a text
;; terminal; C-c C-q, or asking LispM, leaves it and the frame goes, the
;; desktop as it was.  To start LispM in Focus Mode instead, see
;; lispm-desktop-start-as.el.
;;
;; LispM is lispm-agent, found or installed by lispm-desktop-deps.el: a
;; copy already on `load-path', else a checkout beside the desktop's, else
;; one package-vc installs from its repository.

;;; Code:

(require 'lispm-desktop-ai)
(require 'lispm-desktop-apps)
(require 'lispm-desktop-app-window)
(require 'lispm-desktop-deps)
(require 'lispm-desktop-form)
(require 'lispm-desktop-i18n)
(require 'lispm-desktop-platinum)
(require 'lispm-desktop-start-as)

(defvar lispm-desktop-conversation-modes)
(defvar lispm-interface)
(defvar lispm-chat-agent)
(defvar lispm-session-agent)
(declare-function lispm-sessions "lispm-runtime" ())
(declare-function lispm-agent-display-buffer "lispm-agent" (agent))
(declare-function lispm-start "lispm-runtime" (&optional role root))
(declare-function lispm-system-agent "lispm-runtime" ())
(declare-function lispm-maybe-setup-model "lispm-backend-form" (&optional agent))
(declare-function lispm-desktop-app-ui-menus "lispm-desktop-app-ui" (app))
(declare-function lispm-resume-file "lispm-runtime" (file))
(declare-function lispm-rename-session "lispm-runtime" (file title))
(declare-function lispm-session-files "lispm-runtime" (id))
(declare-function lispm-agents-session-opened "lispm-agents" (agent id &optional time))
(declare-function lispm-language-changed "lispm-i18n" ())
(declare-function lispm-agent-attended "lispm-core" (agent))
(declare-function lispm-agent-busy-p "lispm-core" (agent))
(declare-function lispm-agent-entry "lispm-core" (agent))
(declare-function lispm-agent-id "lispm-core" (agent))
(declare-function lispm-agent-name "lispm-core" (agent))
(declare-function lispm-agent-root "lispm-core" (agent))
(declare-function lispm-agent-view "lispm-core" (agent))
(declare-function lispm-system-agent-p "lispm-bar" (agent))
(declare-function lispm-bar-open-p "lispm-bar" ())
(declare-function lispm-desktop-genera--look-p "lispm-desktop-genera" (&optional look))
(defvar lispm-bar--asked)
(defvar lispm-bar-entrypoint nil)
(defvar lispm-system-prompt-functions)
(defvar lispm-request-context-functions nil)
(defvar lispm-desktop-genera--listener-ai-active)
(defvar lispm-desktop-genera--listener-history)
(defvar lispm-desktop-finder--directory)
(declare-function lispm-agent-status-record "lispm-runtime" (agent))
(declare-function lispm-tell "lispm-turns" (agent text &rest args))
(declare-function lispm-stop-at-condition "lispm-conditions" (agent))
(declare-function lispm-chat-schedule "lispm-chat-view" (agent))
(declare-function lispm-read-role "lispm-agent" (prompt))
(declare-function lispm-mode-line-mode "lispm-agent" (&optional arg))
(declare-function lispm-desktop-store-skill-sources "lispm-desktop-store" ())
(defvar lispm-skill-sources)
(declare-function lispm-desktop-setup-bar "lispm-desktop-bar" ())
(declare-function lispm-terminal "lispm-terminal" (&optional agent))
(declare-function lispm-terminal-soon "lispm-terminal" (function))
(declare-function lispm-terminal-quit "lispm-terminal" ())
(declare-function lispm-stage-set-enabled "lispm-stage" (enabled))
(declare-function lispm-ui-effect "lispm-ui-frp" (source fn &optional immediate))
(declare-function lispm-ui-effect-p "lispm-ui-frp" (obj))
(declare-function lispm-ui-signal-p "lispm-ui-frp" (obj))
(defvar lispm-terminal-mode)
(defvar lispm-terminal-keys-mode)
(defvar lispm-terminal-enter-function)
(defvar lispm-terminal-leave-function)
(defvar lispm-desktop-sidebar-view-signal)
(defvar lispm-stage-enabled-predicate)
(defvar lispm-stage-conversation-buffer-predicate)
(defvar lispm-stage-excluded-window-predicate)
(defvar lispm-stage-frame-function)

(defvar lispm-desktop-lispm--stage-effect nil
  "Reactive `lispm-ui-effect' syncing sidebar view into `lispm-stage'.")

;;;; Sessions as lispm-desktop-ai sees them

(defun lispm-desktop-lispm--session (session)
  "Return the LispM SESSION description as a lispm-desktop-ai session plist."
  (list :agent 'lispm
        :id (plist-get session :id)
        :cwd (plist-get session :root)
        :title (plist-get session :title)
        :started (plist-get session :started)
        :time (plist-get session :time)
        :file (plist-get session :file)
        ;; One started for another agent is listed under that agent's.
        :parent (plist-get session :parent)))

(defun lispm-desktop-lispm-sessions ()
  "Return every recorded LispM session as lispm-desktop-ai session plists."
  (mapcar #'lispm-desktop-lispm--session (lispm-sessions)))

(defun lispm-desktop-lispm--compose (buffer)
  "Put point where BUFFER's next message is written; return BUFFER."
  (with-current-buffer buffer
    (goto-char (point-max)))
  buffer)

(defun lispm-desktop-lispm-new (directory &optional role)
  "Start a LispM agent of ROLE in DIRECTORY; return its chat."
  (let ((agent (lispm-start role directory)))
    (prog1 (lispm-desktop-lispm--compose (lispm-agent-display-buffer agent))
      (when (fboundp 'lispm-maybe-setup-model)
        (lispm-maybe-setup-model agent)))))

(defun lispm-desktop-lispm-resume (session)
  "Resume the LispM SESSION; return its chat."
  (lispm-desktop-lispm--compose
   (lispm-agent-display-buffer (lispm-resume-file (plist-get session :file)))))

(defun lispm-desktop-lispm-buffer-p (buffer)
  "Return non-nil when BUFFER is where a live LispM agent is talked to.
In the chat interface, the chat view represents the conversation once
created; a background agent without a chat view yet is represented by
its session transcript so every live agent appears once."
  (and (buffer-live-p buffer)
       (if (eq (bound-and-true-p lispm-interface) 'chat)
           (or (and (eq (buffer-local-value 'major-mode buffer) 'lispm-chat-mode)
                    (buffer-local-value 'lispm-chat-agent buffer))
               (when-let* ((_ (buffer-local-value 'lispm-session-mode buffer))
                           (agent (buffer-local-value 'lispm-session-agent buffer)))
                 (and (not (buffer-live-p (lispm-agent-view agent)))
                      agent)))
         (and (buffer-local-value 'lispm-session-mode buffer)
              (buffer-local-value 'lispm-session-agent buffer)))
       t))

(defun lispm-desktop-lispm-send (buffer text)
  "Put TEXT at the end of the input of LispM BUFFER; RET sends it."
  (with-current-buffer buffer
    (goto-char (point-max))
    (unless (or (bolp) (eq major-mode 'lispm-chat-mode)) (insert "\n"))
    (insert text)))

(defun lispm-desktop-lispm-submit (buffer text)
  "Submit TEXT immediately as the user's next message to LispM BUFFER."
  (if-let* ((agent (and (buffer-live-p buffer)
                        (with-current-buffer buffer
                          (lispm-desktop-lispm--buffer-agent)))))
      (progn
        (when (fboundp 'lispm-stop-at-condition)
          (lispm-stop-at-condition agent))
        (lispm-tell agent text)
        (when (fboundp 'lispm-chat-schedule)
          (lispm-chat-schedule agent)))
    (lispm-desktop-lispm-send buffer text)))

(defun lispm-desktop-lispm-rename (session title)
  "Give the LispM SESSION the TITLE shown in session lists."
  (lispm-rename-session (plist-get session :file) title))

(defun lispm-desktop-lispm-files (session)
  "Return the files recording the LispM SESSION."
  (lispm-session-files (plist-get session :id)))

;;;; Buffers

(defun lispm-desktop-lispm--buffer-agent ()
  "The LispM agent of the current buffer, if it is where one is talked to."
  (and (lispm-desktop-lispm-buffer-p (current-buffer))
       (if (eq major-mode 'lispm-chat-mode) lispm-chat-agent lispm-session-agent)))

(defun lispm-desktop-lispm--tag-buffer ()
  "Tag a LispM chat or session buffer: its session id, title and layout.
Record a newly opened session once; later status changes keep its order.
lispm-desktop-ai reads these tags."
  (when-let* ((agent (lispm-desktop-lispm--buffer-agent)))
    (let ((id (lispm-agent-id agent)))
      (unless (equal id lispm-agents-buffer-session-id)
        (setq lispm-agents-buffer-launched (float-time))
        (when (fboundp 'lispm-agents-session-opened)
          (lispm-agents-session-opened 'lispm id lispm-agents-buffer-launched)))
      (setq lispm-agents-buffer-session-id id
            lispm-agents-buffer-title (or lispm-agents-buffer-title
                                          (symbol-name (lispm-agent-name agent)))))
    (when (or (not (eq (bound-and-true-p lispm-interface) 'chat))
              (not (bound-and-true-p lispm-session-mode)))
      (setq-local lispm-desktop-conversation-buffer t))))

(defun lispm-desktop-lispm--status (buffer)
  "Return what the LispM agent talked to in BUFFER is doing, as
`lispm-agents-status-functions' say it: blocked while it waits for its
user, see `lispm-agent-status-record'; nil for any other buffer."
  (when-let* ((agent (with-current-buffer buffer (lispm-desktop-lispm--buffer-agent))))
    (lispm-agent-status-record agent)))

(defun lispm-desktop-lispm--changed (agent)
  "Keep AGENT's buffer tagged, and say its sessions changed.
A turn the user began takes an archived session out of the archive,
see `lispm-agents-user-wrote'; resuming one to look at it does not."
  (let ((view (lispm-agent-view agent)))
    ;; /clear gives a standing agent a new session in the same chat.
    (when (buffer-live-p view)
      (with-current-buffer view (lispm-desktop-lispm--tag-buffer))))
  (when (and (lispm-agent-busy-p agent) (lispm-agent-attended agent))
    (lispm-agents-user-wrote 'lispm (lispm-agent-id agent)))
  (run-hooks 'lispm-agents-changed-hook))

;;;; Commands

(defun lispm-desktop-agent-lispm-new (&optional role)
  "Start a new LispM agent at the current project root.
With a prefix argument, choose its ROLE."
  (interactive (list (and current-prefix-arg
                          ;; lispm-agent before 0.8.0 reads it under a private name.
                          (funcall (if (fboundp 'lispm-read-role) #'lispm-read-role 'lispm--read-role)
                                   (lispm-desktop-tr "Role")))))
  (if role
      (lispm-agents-show (lispm-desktop-lispm-new (lispm-agents-default-directory) role))
    (lispm-agents-new 'lispm)))

;;;; LispM's terminal, entered from the desktop

(defvar lispm-desktop-lispm-terminal--frame nil
  "The frame LispM's terminal was entered in from the desktop, or nil.")

(defvar lispm-desktop-lispm-terminal--from nil
  "The window selected as LispM's terminal was entered, given the
keyboard back as it is left.")

(defun lispm-desktop-lispm-terminal-open-p ()
  "Return non-nil while LispM's terminal is entered from the desktop."
  (frame-live-p lispm-desktop-lispm-terminal--frame))

(defun lispm-desktop-lispm-terminal--parameters (screen)
  "Return the parameters of a frame for LispM's terminal over SCREEN, the
frame the desktop is drawn in: where SCREEN is and as large, or full
screen as it is, with none of the desktop's bars or window dividers, and
no screen of the desktop's, see `lispm-desktop-apps-screen-p'.  On a
text terminal a frame fills the terminal anyway."
  `((name . ,(lispm-desktop-tr "Focus Mode"))
    (lispm-desktop-own-frame . lispm-terminal)
    (menu-bar-lines . 0) (tool-bar-lines . 0) (tab-bar-lines . 0)
    (vertical-scroll-bars . nil) (horizontal-scroll-bars . nil)
    (right-divider-width . 0) (bottom-divider-width . 0)
    ,@(when (display-graphic-p screen)
        (if-let* ((fullscreen (frame-parameter screen 'fullscreen)))
            `((fullscreen . ,fullscreen))
          (let ((position (frame-position screen)))
            `((left . ,(car position)) (top . ,(cdr position))
              (undecorated . ,(frame-parameter screen 'undecorated))
              (width . (text-pixels . ,(frame-text-width screen)))
              ;; The menu bar, in the tab bar, is the screen's own.
              (height . (text-pixels . ,(+ (frame-text-height screen)
                                           (if (fboundp 'tab-bar-height) (tab-bar-height screen t) 0))))))))))

(defun lispm-desktop-lispm-terminal (&optional agent)
  "Enter Focus Mode now: LispM's terminal, the sessions, a listener and a
who line, used from the keyboard, in a frame of its own over the desktop; the
listener talks to AGENT, by default to LispM or the agent it talked to
last.  \`C-c C-q' leaves it, the desktop as it was.  Entered already,
the terminal comes in front."
  (interactive)
  (unless (lispm-desktop-lispm-terminal-available-p)
    (user-error (lispm-desktop-tr "This LispM Agent has no Focus Mode")))
  (if (lispm-desktop-lispm-terminal-open-p)
      (let ((frame lispm-desktop-lispm-terminal--frame))
        (select-frame-set-input-focus frame)
        (when agent
          (lispm-terminal agent)
          (set-window-parameter (frame-selected-window frame) 'tab-line-format 'none)))
    (require 'lispm-terminal)
    (let* ((from (selected-window))
           ;; None of the desktop's ways with a new frame: a screen's menu
           ;; bar, glass.
           (frame (let ((after-make-frame-functions nil)
                        (before-make-frame-hook nil))
                    (make-frame (lispm-desktop-lispm-terminal--parameters (lispm-desktop-apps-screen))))))
      (setq lispm-desktop-lispm-terminal--frame frame
            lispm-desktop-lispm-terminal--from from)
      (select-frame-set-input-focus frame)
      (condition-case err
          (if agent (lispm-terminal agent) (lispm-terminal))
        (error (delete-frame frame t)
               (signal (car err) (cdr err))))
      ;; The listener has no title bar, as the windows beside it have
      ;; none: the desktop gives every window one.
      (set-window-parameter (frame-selected-window frame) 'tab-line-format 'none))))

(defun lispm-desktop-lispm-terminal-leave-soon ()
  "Leave Focus Mode, entered from the desktop, as \`C-c C-q' does, once
the command or the tool call under way is over, as an agent asked in it
to bring the desktop back does; return non-nil when it was open."
  (when (lispm-desktop-lispm-terminal-open-p)
    (lispm-terminal-soon #'lispm-terminal-quit)
    t))

(defun lispm-desktop-lispm-terminal-enter (agent)
  "Enter LispM's terminal for AGENT, asked by the tool terminal_enter, in a
frame of its own as `lispm-desktop-lispm-terminal' does, once the tool
call is over: the desktop's frame stays as it is.  This is
`lispm-terminal-enter-function' on the desktop; nil, for the usual words."
  (lispm-terminal-soon (lambda () (lispm-desktop-lispm-terminal agent)))
  nil)

(defvar-local lispm-desktop-lispm-terminal--line-numbers nil
  "Non-nil in a buffer whose line numbers LispM's terminal hides.")

(defun lispm-desktop-lispm-terminal--keys-changed ()
  "Hide the line numbers the desktop gives every buffer while LispM's
terminal shows it, as its keys are on there, and show them again as it
leaves.  Turned off as the buffer's mode is set, as that of the
sessions is, the desktop's global mode leaves them off.  This is a
`lispm-terminal-keys-mode-hook' function."
  (if lispm-terminal-keys-mode
      (when (fboundp 'display-line-numbers-mode)
        (setq lispm-desktop-lispm-terminal--line-numbers (bound-and-true-p display-line-numbers-mode))
        (display-line-numbers-mode -1))
    (when lispm-desktop-lispm-terminal--line-numbers
      (kill-local-variable 'lispm-desktop-lispm-terminal--line-numbers)
      (display-line-numbers-mode 1))))

(defun lispm-desktop-lispm-terminal--left ()
  "Close the frame LispM's terminal was entered in once the terminal
leaves it: by \`C-c C-q', or for another frame.  The frame goes before
the terminal would give it back as it was.  This is a
`lispm-terminal-mode-hook' function."
  (when (and (not (bound-and-true-p lispm-terminal-mode)) (lispm-desktop-lispm-terminal-open-p))
    (delete-frame lispm-desktop-lispm-terminal--frame t)))

(defun lispm-desktop-lispm-terminal--deleted (frame)
  "Give the keyboard back to the window the terminal was entered from as
FRAME, the terminal's, goes, however it goes, unless that window is gone
or hidden in the Dock.  This is a `delete-frame-functions' function, run
before Emacs chooses a frame to select."
  (when (eq frame lispm-desktop-lispm-terminal--frame)
    (let ((from lispm-desktop-lispm-terminal--from))
      (setq lispm-desktop-lispm-terminal--frame nil
            lispm-desktop-lispm-terminal--from nil)
      (when (and (eq frame (selected-frame)) (window-live-p from)
                 (eq (frame-visible-p (window-frame from)) t))
        (select-frame-set-input-focus (window-frame from))
        (select-window from)))))

(defun lispm-desktop-lispm-setup-terminal ()
  "Make LispM's terminal the desktop's Focus Mode, when LispM Agent has
it: entered on \`C-c T', see `lispm-desktop-lispm-terminal', and from the
Application menu, see `lispm-desktop-apps-application-items'."
  (when (lispm-desktop-lispm-terminal-available-p)
    (keymap-global-set "C-c T" #'lispm-desktop-lispm-terminal)
    ;; Asked of LispM, the terminal is entered so too, never in the
    ;; desktop's own frame; it is left as by C-c C-q, as the terminal
    ;; leaves by itself, and the frame goes with it.
    (setq lispm-terminal-enter-function #'lispm-desktop-lispm-terminal-enter)
    (add-hook 'lispm-terminal-mode-hook #'lispm-desktop-lispm-terminal--left)
    (add-hook 'lispm-terminal-keys-mode-hook #'lispm-desktop-lispm-terminal--keys-changed)
    ;; Before the terminal's own, which leaves it as its frame goes.
    (add-hook 'delete-frame-functions #'lispm-desktop-lispm-terminal--deleted -90)))

(declare-function lispm-desktop-settings-show "lispm-desktop-settings" (&optional panel))
(declare-function lispm-model-status "lispm-settings" ())

(defun lispm-desktop-lispm-settings ()
  "Open LispM Agent's settings panel in its control panel window."
  (interactive)
  (when (fboundp 'lispm-desktop-settings-show)
    (lispm-desktop-settings-show 'lispm)))

(defun lispm-desktop-lispm-security ()
  "Open the Security & Encryption control panel in its window."
  (interactive)
  (when (fboundp 'lispm-desktop-settings-show)
    (lispm-desktop-settings-show 'security)))

(defun lispm-desktop-lispm-chat-buttons ()
  "Return the toolbar buttons of LispM Agent's window."
  `((,(lispm-desktop-tr-noop "New Session") lispm-new-session)
    (,(lispm-desktop-tr-noop "Set Up a Model…") lispm-setup-model)
    (,(lispm-desktop-tr-noop "Settings…") lispm-desktop-lispm-settings)
    (,(lispm-desktop-tr-noop "Security…") lispm-desktop-lispm-security)))

(defvar lispm-desktop-lispm-status-cache-ttl 2.0
  "Seconds to reuse cached model status in `lispm-desktop-lispm-chat-status'.")

(defvar lispm-desktop-lispm--status-cache nil
  "Cached `(TIMESTAMP . STATUS)' returned by `lispm-model-status'.")

(defun lispm-desktop-lispm--invalidate-status-cache (&rest _)
  "Clear cached model status so the next draw queries `lispm-model-status'."
  (setq lispm-desktop-lispm--status-cache nil))

(defun lispm-desktop-lispm--model-status ()
  "Return cached `lispm-model-status' when within TTL, or refresh it."
  (let ((now (float-time)))
    (if (and lispm-desktop-lispm--status-cache
             (< (- now (car lispm-desktop-lispm--status-cache))
                lispm-desktop-lispm-status-cache-ttl))
        (cdr lispm-desktop-lispm--status-cache)
      (let ((status (lispm-model-status)))
        (setq lispm-desktop-lispm--status-cache (cons now status))
        status))))

(with-eval-after-load 'lispm-settings
  (add-hook 'lispm-settings-change-hook #'lispm-desktop-lispm--invalidate-status-cache))

(with-eval-after-load 'lispm-auth
  (add-hook 'lispm-auth-lock-hook #'lispm-desktop-lispm--invalidate-status-cache)
  (add-hook 'lispm-auth-auto-lock-hook #'lispm-desktop-lispm--invalidate-status-cache))

(defun lispm-desktop-lispm-chat-status ()
  "Return the status placards at the bottom of LispM Agent's window."
  (when (fboundp 'lispm-model-status)
    (let* ((status (lispm-desktop-lispm--model-status))
           (backend (plist-get status :backend))
           (model (plist-get status :model))
           (msg (plist-get status :message)))
      (delq nil
            (list (if (and backend model)
                      (format "%s · %s" backend model)
                    (lispm-desktop-tr "No model configured"))
                  msg)))))

(defun lispm-desktop-lispm-open ()
  "Open LispM's own conversation in its application window."
  (interactive)
  (let* ((agent (lispm-system-agent))
         (chat (lispm-desktop-lispm--compose (lispm-agent-display-buffer agent)))
         (frame (lispm-desktop-app-window-show
                 'lispm
                 :name (lispm-desktop-tr "LispM Agent")
                 :buffer chat)))
    (unless (window-live-p (frame-root-window frame))
      (delete-other-windows (frame-first-window frame)))
    (let ((window (frame-root-window frame)))
      (unless (eq (window-buffer window) chat)
        (set-window-dedicated-p window nil)
        (set-window-buffer window chat)
        (set-window-dedicated-p window t)))
    (unless noninteractive
      (redisplay t))
    (when (fboundp 'lispm-maybe-setup-model)
      (with-selected-frame frame
        (lispm-maybe-setup-model agent)))
    frame))

(defun lispm-desktop-lispm-setup-app ()
  "Make LispM Agent an application of its own, in a window of its own."
  (lispm-desktop-app-window-define 'lispm
                                   :name (lispm-desktop-tr-noop "LispM Agent")
                                   :size '(720 . 560)
                                   :params '((unsplittable . t))
                                   :documents 'keep
                                   :close #'lispm-desktop-app-window-close-box)
  (lispm-desktop-define-app 'lispm
                            :name (lispm-desktop-tr-noop "LispM Agent")
                            :icon "lispm"
                            :folder "lispm-32"
                            :description (lispm-desktop-tr-noop "Talk to LispM, the system's agent, in a window of its own.")
                            :standalone t
                            :menus (lambda () (lispm-desktop-app-ui-menus 'lispm))
                            :activate #'lispm-desktop-lispm-open
                            :visible (lambda () (lispm-desktop-app-window-open-p 'lispm))
                            :listed-while-open t))

(defun lispm-desktop--system-skills ()
  "Return where the desktop's own skills are, as LispM Agent's
`lispm-skill-sources' are told: the manuals of the desktop, its Control
Panels and its App Store, `lispm-desktop-skill-directory'."
  (list (list :directory lispm-desktop-skill-directory :origin "LispM Desktop")))

(defun lispm-desktop-lispm--system-prompt (_agent)
  "Describe LispM Desktop's UI surfaces and self-introspection for new sessions."
  (concat
   "# LispM Desktop environment & self-introspection\n"
   "- You run inside LispM Desktop (`~/.lispm/lispm-desktop/'), which provides"
   " classic workstation looks (`genera' for Symbolics Open Genera 2.0,"
   " `platinum' for Mac OS 9 Platinum, `win3' for Windows 3.1, and `os2' for"
   " OS/2 Warp), floating application windows (`desktop', `finder', `editor',"
   " `browser', `store', `settings', `lispm'), and Focus Mode (`C-c T').\n"
   "- In the `genera' look, there is no top menu bar or desktop icon column;"
   " the root screen (` *Desktop*') and editor welcome screen (`*GNU Emacs*')"
   " are `Dynamic Lisp Listener 1', with an interactive `Command: █' prompt at"
   " the bottom, an inverse-video Mouse Documentation Line, and a white"
   " Who-Line. Typing at `Command: █' and pressing Return first matches"
   " built-in Genera commands (`Home', `Emacs', `Browser', `Applications',"
   " `App Store', `Control Panels', `Focus Mode', `Help Commands', `Clear'),"
   " evaluates `(...)' S-expressions locally as Emacs Lisp, and routes other"
   " inputs to LispM's system agent, displaying the reply inline above"
   " `Command: █'.\n"
   "- Each turn provides a `[Current LispM scenario]' block with your live"
   " invocation surface, active desktop look, open floating windows, and"
   " recent Listener command history. Consult it and use the `desktop' and"
   " `settings' skills (via `search_tools' / `skill') or `eval_elisp' /"
   " `describe_symbol' to introspect live state rather than guessing."))

(defun lispm-desktop-lispm--describe-window (frame)
  "Return a concise description of floating desktop window FRAME."
  (let* ((id (or (lispm-desktop-app-window-id frame) 'unknown))
         (title (or (frame-parameter frame 'name) (symbol-name id)))
         (app (or (frame-parameter frame 'lispm-desktop-app) id))
         (rolled (and (lispm-desktop-app-window-rolled-p frame) ", rolled up"))
         (finder-detail
          (when (eq id 'finder)
            (when-let* ((buf (or (and (frame-live-p frame)
                                      (window-buffer (frame-selected-window frame)))
                                 (get-buffer " *LispM Finder*")))
                        (dir (buffer-local-value 'lispm-desktop-finder--directory buf)))
              (cond
               ((stringp dir)
                (let ((abbr (abbreviate-file-name dir)))
                  (if (ignore-errors (file-equal-p dir "~"))
                      (format ", showing %s (Home folder)" abbr)
                    (format ", showing %s" abbr))))
               ((symbolp dir)
                (format ", showing %s folder" dir)))))))
    (format "%s (%S, app: %s%s%s)"
            id title app (or finder-detail "") (or rolled ""))))

(defun lispm-desktop-lispm--active-surface (agent system-p genera-p in-focus)
  "Describe the active interaction surface for AGENT."
  (let* ((entry-id (and (fboundp 'lispm-agent-entry)
                        (plist-get (ignore-errors (funcall 'lispm-agent-entry agent)) :id)))
         (from-bar-ask (and system-p
                            (bound-and-true-p lispm-bar--asked)
                            entry-id
                            (equal entry-id (cdr lispm-bar--asked)))))
    (cond
     ((and system-p
           from-bar-ask
           (or (eq (bound-and-true-p lispm-bar-entrypoint) 'genera-listener)
               (and (null (bound-and-true-p lispm-bar-entrypoint))
                    genera-p
                    (bound-and-true-p lispm-desktop-genera--listener-ai-active))))
      (concat
       "Active surface: Dynamic Lisp Listener 1 (\"Command: █\" prompt at the bottom of the Open Genera 2.0 screen; there is NO top LispM bar in the genera look, and this is NOT a separate chat window).\n"
       "Listener dispatch rules: Typing at \"Command: █\" and pressing Return first matches built-in Genera commands (e.g. \"Home\", \"Emacs\", \"Browser\", \"Applications\", \"App Store\", \"Control Panels\", \"Focus Mode\", \"Help Commands\", \"Clear\"), evaluates \"(...)\" S-expressions locally as Emacs Lisp, and routes other inputs to you (LispM). Your reply streams inline directly above \"Command: █\"."))
     ((and system-p
           (or (and (fboundp 'lispm-bar-open-p) (lispm-bar-open-p))
               from-bar-ask))
      "Active surface: LispM Bar (one-line popup field with compact reply panel).")
     (in-focus
      "Active surface: Focus Mode (LispM full-frame keyboard terminal with *LispM Sessions* on the left, active chat listener on the right, and who-line at the bottom).")
     (system-p
      (format "Active surface: LispM Agent chat / session buffer (%s)."
              (buffer-name (or (and (fboundp 'lispm-agent-view)
                                    (ignore-errors (funcall 'lispm-agent-view agent)))
                               (current-buffer)))))
     (t
      (format "Active surface: Project agent chat / session buffer (%s, root: %s)."
              (buffer-name (or (and (fboundp 'lispm-agent-view)
                                    (ignore-errors (funcall 'lispm-agent-view agent)))
                               (current-buffer)))
              (abbreviate-file-name (or (and (fboundp 'lispm-agent-root)
                                             (ignore-errors (funcall 'lispm-agent-root agent)))
                                        default-directory)))))))

(defun lispm-desktop-lispm--request-context (agent)
  "Return live LispM Desktop and Listener scenario introspection for AGENT."
  (let* ((system-p (and (fboundp 'lispm-system-agent-p)
                        (lispm-system-agent-p agent)))
         (genera-p (and (fboundp 'lispm-desktop-genera--look-p)
                        (lispm-desktop-genera--look-p)))
         (in-focus (or (lispm-desktop-lispm-terminal-open-p)
                       (and (fboundp 'lispm-terminal-p) (lispm-terminal-p))))
         (surface (lispm-desktop-lispm--active-surface agent system-p genera-p in-focus))
         (look-desc
          (pcase lispm-desktop-look
            ('genera "genera (Symbolics Open Genera 2.0 1-bit monochrome workstation chrome; full screen is Dynamic Lisp Listener 1 with left 1-bit scrollbar, inverse-video Mouse Documentation Line, and bottom Who-Line; no top menu bar)")
            ('platinum "platinum (Mac OS 9 Platinum desktop with top menu bar and desktop icons on the right)")
            ('win3 "win3 (Windows 3.1 desktop)")
            ('os2 "os2 (OS/2 Warp desktop)")
            (other (format "%s" other))))
         (front (ignore-errors (lispm-desktop-apps-frontmost)))
         (screen (ignore-errors (lispm-desktop-apps-screen)))
         (windows (and screen
                       (seq-filter #'frame-visible-p
                                   (ignore-errors (lispm-desktop-apps-windows-in-order screen)))))
         (win-desc (if windows
                       (mapconcat #'lispm-desktop-lispm--describe-window windows "; ")
                     "none (bare desktop / Dynamic Lisp Listener 1 is unobstructed)"))
         (hist (and (boundp 'lispm-desktop-genera--listener-history)
                    (seq-take lispm-desktop-genera--listener-history 6)))
         (sel-buf (window-buffer (selected-window))))
    (string-join
     (delq nil
           (list
            surface
            (format "Desktop look: %s, theme: %s%s%s."
                    look-desc lispm-desktop-theme
                    (if in-focus ", Focus Mode active" "")
                    (if (ignore-errors (lispm-desktop-apps-hidden-p))
                        ", desktop hidden in Dock"
                      ""))
            (format "Frontmost desktop application: %s." (or front 'desktop))
            (format "Open floating desktop windows (front to back): %s." win-desc)
            (when (or genera-p hist)
              (format "Recent Dynamic Lisp Listener 1 Command history (newest first): %S."
                      hist))
            (when (buffer-live-p sel-buf)
              (format "Selected Emacs buffer: %S (%s)."
                      (buffer-name sel-buf)
                      (buffer-local-value 'major-mode sel-buf)))
            "Introspection tools: Use the \"desktop\" skill (desktop_apps, desktop_windows, desktop_open, desktop_folder, desktop_window) or \"settings\" skill via search_tools/skill, or inspect live Emacs state directly with eval_elisp and describe_symbol."))
     "\n")))

(defun lispm-desktop-lispm--stage-conversation-p (buffer)
  "Return non-nil when BUFFER is a desktop conversation or terminal buffer."
  (and (buffer-live-p buffer)
       (or (and (local-variable-p 'lispm-desktop-conversation-buffer buffer)
                (buffer-local-value 'lispm-desktop-conversation-buffer buffer))
           (lispm-desktop-terminal-p buffer))))

(defun lispm-desktop-lispm--stage-backdrop-p (window)
  "Return non-nil when WINDOW displays the desktop root backdrop."
  (and (window-live-p window)
       (provided-mode-derived-p
        (buffer-local-value 'major-mode (window-buffer window))
        'lispm-desktop-mode)))

(defun lispm-desktop-lispm--setup-stage ()
  "Connect `lispm-stage' host predicates and sidebar FRP signal on the desktop."
  (when (featurep 'lispm-stage)
    (setq lispm-stage-enabled-predicate
          (lambda ()
            (not (memq (lispm-desktop-sidebar-current-view) '(files shells))))
          lispm-stage-conversation-buffer-predicate
          #'lispm-desktop-lispm--stage-conversation-p
          lispm-stage-excluded-window-predicate
          #'lispm-desktop-lispm--stage-backdrop-p
          lispm-stage-frame-function
          (lambda ()
            (and (fboundp 'lispm-desktop-editor-frame)
                 (lispm-desktop-editor-frame))))
    (when (and (boundp 'lispm-desktop-sidebar-view-signal)
               (fboundp 'lispm-ui-signal-p)
               (lispm-ui-signal-p lispm-desktop-sidebar-view-signal)
               (not (and (fboundp 'lispm-ui-effect-p)
                         (lispm-ui-effect-p lispm-desktop-lispm--stage-effect))))
      (setq lispm-desktop-lispm--stage-effect
            (lispm-ui-effect
             lispm-desktop-sidebar-view-signal
             (lambda (view)
               (lispm-stage-set-enabled (not (memq view '(files shells)))))
             t)))))

(defun lispm-desktop-setup-lispm ()
  "Load LispM Agent and register its agents with the agent tools."
  (lispm-desktop-deps-ensure 'lispm)
  (require 'lispm-agent)
  (lispm-desktop-lispm--setup-stage)
  ;; LispM's agents find the desktop's skills, and those the App Store
  ;; installed with its applications; LispM knows nothing of the desktop,
  ;; so the desktop tells it.  The desktop's come last: a skill of a later
  ;; source replaces one of the same name, and no catalog's replaces one
  ;; of the desktop's own.
  (when (boundp 'lispm-skill-sources)
    (add-hook 'lispm-skill-sources #'lispm-desktop-store-skill-sources)
    (add-hook 'lispm-skill-sources #'lispm-desktop--system-skills 90))
  (when (boundp 'lispm-system-prompt-functions)
    (add-hook 'lispm-system-prompt-functions #'lispm-desktop-lispm--system-prompt))
  (when (boundp 'lispm-request-context-functions)
    (add-hook 'lispm-request-context-functions #'lispm-desktop-lispm--request-context))
  (lispm-agents-define
   'lispm
   :name "LispM"
   :icon `(lispm-agents-image-icon
           ,(expand-file-name "lispm-lambda.png" lispm-desktop-agent-icon-directory) nil)
   :text-icon "λ"
   :command #'lispm-desktop-agent-lispm-new
   :key "l"
   :built-in t
   :sessions #'lispm-desktop-lispm-sessions
   :new #'lispm-desktop-lispm-new
   :resume #'lispm-desktop-lispm-resume
   :buffer-p #'lispm-desktop-lispm-buffer-p
   :send #'lispm-desktop-lispm-send
   :submit #'lispm-desktop-lispm-submit
   :rename #'lispm-desktop-lispm-rename
   :files #'lispm-desktop-lispm-files
   ;; Its ids are dated and end in random digits.
   :short-id (lambda (id) (car (last (split-string id "-")))))

  ;; A chat keeps to the session column from the moment it is created.
  (add-to-list 'lispm-desktop-conversation-modes 'lispm-chat-mode)
  (add-hook 'lispm-chat-mode-hook #'lispm-desktop-lispm--tag-buffer)
  (add-hook 'lispm-session-mode-hook #'lispm-desktop-lispm--tag-buffer)
  (add-hook 'lispm-state-change-functions #'lispm-desktop-lispm--changed)
  ;; Lists of the sessions say when one of LispM's agents waits for the user.
  (add-hook 'lispm-agents-status-functions #'lispm-desktop-lispm--status)
  (add-hook 'lispm-title-change-functions #'lispm-desktop-lispm--changed)
  ;; LispM speaks the desktop's language, unless `lispm-language' says
  ;; another; it knows nothing of the desktop, so the desktop tells it.
  (when (boundp 'lispm-language-functions)
    (add-hook 'lispm-language-functions #'lispm-desktop-current-language)
    (add-hook 'lispm-desktop-language-changed-hook #'lispm-language-changed))
  (lispm-mode-line-mode 1)
  ;; LispM itself, the system's agent, has a bar of its own in the menu
  ;; bar, and the desktop enters LispM's terminal; started as the
  ;; terminal, LispM has neither, and talks to it in its listener, and
  ;; asked to leave the terminal, there is no desktop to go back to: it
  ;; restarts as one.
  (if (lispm-desktop-started-as-terminal-p)
      (setq lispm-terminal-leave-function #'lispm-desktop-start-as-leave-terminal)
    (lispm-desktop-setup-bar)
    (lispm-desktop-lispm-setup-terminal)
    (lispm-desktop-lispm-setup-app)))

(provide 'lispm-desktop-lispm)
;;; lispm-desktop-lispm.el ends here
