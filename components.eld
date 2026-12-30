;; -*- lisp-data -*-
;; Plain data (read, never evaluated): compatible LispM component releases.
(:version "0.34.0-beta.2"
 :components
 ((lispm-ui
   :repo "LispMachineLab/lispm-ui"
   :tag "v0.18.0-beta.1"
   :lisp-dir ".")
  (lispm-kernel
   :repo "LispMachineLab/lispm-kernel"
   :tag "v0.14.0-beta.1"
   :lisp-dir "lisp")
  (lispm-auth
   :repo "LispMachineLab/lispm-auth"
   :tag "v0.2.14-beta.1"
   :lisp-dir ".")
  (lispm-security
   :repo "LispMachineLab/lispm-security"
   :tag "v0.5.4"
   :lisp-dir ".")
  (lispm-agent
   :repo "LispMachineLab/lispm-agent"
   :tag "v0.35.0-beta.2"
   :lisp-dir "lisp")
  (lispm-desktop
   :repo "LispMachineLab/lispm-desktop"
   :tag "v0.34.0-beta.2"
   :lisp-dir "lisp"
   :extra-dirs ("builtin/finder" "builtin/stickies"))))
