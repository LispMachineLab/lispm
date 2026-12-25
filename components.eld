;; -*- lisp-data -*-
;; Plain data (read, never evaluated): compatible LispM component releases.
(:version "0.32.1"
 :components
 ((lispm-ui
   :repo "LispMachineLab/lispm-ui"
   :tag "v0.16.0"
   :lisp-dir ".")
  (lispm-kernel
   :repo "LispMachineLab/lispm-kernel"
   :tag "v0.11.2"
   :lisp-dir "lisp")
  (lispm-auth
   :repo "LispMachineLab/lispm-auth"
   :tag "v0.2.12"
   :lisp-dir ".")
  (lispm-security
   :repo "LispMachineLab/lispm-security"
   :tag "v0.5.3"
   :lisp-dir ".")
  (lispm-agent
   :repo "LispMachineLab/lispm-agent"
   :tag "v0.32.0"
   :lisp-dir "lisp")
  (lispm-desktop
   :repo "LispMachineLab/lispm-desktop"
   :tag "v0.31.6"
   :lisp-dir "lisp"
   :extra-dirs ("builtin/finder" "builtin/stickies"))))
