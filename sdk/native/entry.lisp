;;;; SPDX-License-Identifier: AGPL-3.0-or-later
(dolist (file '("appkit" "lsi" "sdk" "main"))
  (load (merge-pathnames (make-pathname :name file :type "fasl") *load-truename*)))
(lispm.sdk:run)
