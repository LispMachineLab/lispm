#+title: LispM
#+startup: content

#+HTML: <p align="center"><img src="assets/logo/lispm-lambda-rainbow.png" alt="LispM logo" width="200" /></p>
#+HTML: <p align="center"><a href="https://github.com/LispMachineLab/lispm/actions/workflows/test.yml"><img src="https://github.com/LispMachineLab/lispm/actions/workflows/test.yml/badge.svg" alt="test" /></a></p>

*LispM is an AI agent harness and classic-style desktop built on GNU Emacs and the ideas of the Lisp Machine.*

AI agents run inside Emacs rather than beside it. You chat with an agent as in Claude Code; underneath, the conversation is an Org document that is also the model's context, tools are Elisp functions, approvals are TODO states, memory is Org files under git, and agents wake on hooks and delegate to each other. LispM Desktop lays Emacs out as a classic-style desktop workspace for coding agents, ready from the first start.

#+HTML: <p align="center"><img src="https://lispm.ai/assets/demo/lispm-demo.gif" alt="An agent fixes a failing test in Emacs, its conversation is shown as an org document, and it opens a diff window by evaluating Emacs Lisp" /></p>

* Architecture

This repository (=LispMachineLab/lispm=) is the thin top-level umbrella and release manifest (=components.eld=). Each layer lives in its own focused repository:

| Repository | Role |
|------------+------|
| [[https://github.com/LispMachineLab/lispm-desktop][lispm-desktop]] | Classic-style desktop shell, window manager, Control Panels, App Store, Finder, Stickies, and =install.sh= / =install.ps1= |
| [[https://github.com/LispMachineLab/lispm-agent][lispm-agent]] | Emacs-native coding agents, Org transcripts, tools, MCP/ACP, skills, characters, and roster |
| [[https://github.com/LispMachineLab/lispm-kernel][lispm-kernel]] | Runtime layer: background SBCL worker, =lispm-exec=, =lispm-local-http=, and =lispm-websocket= |
| [[https://github.com/LispMachineLab/lispm-auth][lispm-auth]] | Encrypted key store for LispM |
| [[https://github.com/LispMachineLab/lispm-security][lispm-security]] | Static analysis, tool pinning, and OSV security checks |
| [[https://github.com/LispMachineLab/lispm-ui][lispm-ui]] | Pure UI & SDK: classic controls, forms, layout, OS look skins, =lispm-kit=, =lispm-prebuilt=, and =lispm-llm-provider= |

Standalone applications install from [[https://github.com/LispMachineLab/lispm-store][lispm-store]] (including =lispm-browser=, =lispm-writingwell=, =lispm-mail=, =lispm-comfyui=, and =lispm-remote=).

* Installation

** macOS (Apple Silicon) and GNU/Linux (Debian 12/13, Ubuntu 22.04/24.04)

#+begin_src sh
curl -fsSL https://lispm.ai/install.sh | sh
#+end_src

For the experimental Emacs 32 build (macOS):

#+begin_src sh
curl -fsSL https://lispm.ai/install.sh | LISPM_EMACS=32 sh
#+end_src

** FreeBSD (amd64 / arm64)

Install =curl= first if it is not installed yet (=pkg install curl=), then run:

#+begin_src sh
curl -fsSL https://lispm.ai/install.sh | sh
#+end_src

=install.sh= uses an installed GNU Emacs 30.1+ (or installs =emacs= and =git= via =pkg=). Pass =LISPM_EMACS_BIN=/path/to/emacs= to target a specific Emacs build (such as Emacs 32 or a ports build).

For =lispm-kernel=, install SBCL (=pkg install sbcl=); with pinned releases before automatic FreeBSD build fallback, also add =(setopt lispm-kernel-program-source 'build)= to =~/.lispm/user/personal.el=. FreeBSD's default =emacs= package disables =XWIDGETS=, so build =editors/emacs= from ports with =XWIDGETS=on= if you need =lispm-browser=.

** Windows 10/11 (Native GNU Emacs 30.1+)

Run in PowerShell:

#+begin_src powershell
irm https://lispm.ai/install.ps1 | iex
#+end_src

=install.ps1= uses an installed native GNU Emacs 30.1+ (or installs Emacs and Git via =winget=). Set =$env:LISPM_EMACS_BIN= to the full path of =runemacs.exe= or =emacs.exe= to target a specific Emacs build.

** In Your Own Emacs (30.1+)

Install the standalone agent and its runtime/UI dependencies directly (see [[https://github.com/LispMachineLab/lispm-agent#installation][lispm-agent]]), or clone this umbrella beside the component repos and load =lisp/lispm.el=.

* Development & Testing

#+begin_src sh
make test
#+end_src

* License

AGPL-3.0-or-later. See [[file:LICENSE][LICENSE]].
