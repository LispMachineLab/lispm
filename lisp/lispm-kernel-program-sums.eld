;;; lispm-kernel-program-sums.eld --- The kernel programs LispM downloads  -*- lisp-data -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;; The SHA-256 of each program of the release kernel-program-VERSION, as
;; published, compressed: the program lispm-kernel-program.el downloads
;; for these sources.  A program whose SHA-256 is not the one here is
;; refused.  VERSION must be the version of the sources beside this file.
;; `lispm-kernel-program-batch-pin' writes it once the kernel-program
;; workflow has published that release.

(:version "9ad96344b1f366b5"
 :programs (("aarch64-apple-darwin" . "c8c16ea8884e90b97e85ebd2ddd506e9e86562b923da55ab25165a087bc8f6d6")
            ("x86_64-apple-darwin" . "e1ccced50c81356d3455f2d77ca9f34f9476f534be29ed5952babd557ea2391a")
            ("x86_64-unknown-linux-gnu" . "0ddb1cf22cf095e0b3879514574107d3f58c0aa905b55e23bb07ed842dd950b1")))
