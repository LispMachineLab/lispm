;; -*- lisp-data -*-
;; Plain data (read, never evaluated): compatible LispM component releases.
(:version "0.32.0"
 :components
 ((lispm-ui
   :repo "LispMachineLab/lispm-ui"
   :tag "v0.16.0"
   :lisp-dir ".")
  (lispm-kernel
   :repo "LispMachineLab/lispm-kernel"
   :tag "v0.11.2"
   :lisp-dir "lisp"
   :extra-dirs ("runtime/auth" "runtime/security"))
  (lispm-agent
   :repo "LispMachineLab/lispm-agent"
   :tag "v0.31.3"
   :lisp-dir "lisp")
  (lispm-desktop
   :repo "LispMachineLab/lispm-desktop"
   :tag "v0.31.5"
   :lisp-dir "lisp"
   :extra-dirs ("builtin/finder" "builtin/stickies"))))
