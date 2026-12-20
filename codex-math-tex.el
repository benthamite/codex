;;; codex-math-tex.el --- Typeset Codex math locally -*- lexical-binding: t; -*-

;; Copyright (C) 2026  Pablo Stafforini

;; This file is NOT part of GNU Emacs.

;; This program is free software; you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:
;; Turn math into transparent SVGs asynchronously.  Never accept a TeX
;; document, a preamble, file names or command line options from a message.
;; Only math tokens go into the fixed document below.

;;; Code:
(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'codex-math)

(defconst codex--tex-environments
  '("matrix" "pmatrix" "bmatrix" "Bmatrix" "vmatrix" "Vmatrix"
    "smallmatrix" "array" "cases" "dcases" "rcases" "drcases"
    "aligned" "alignedat" "gathered" "multlined" "subarray" "split")
  "Environments usable inside a math box.")

(defconst codex--tex-commands
  (append
   (mapcar #'car codex--math-symbols)
   (split-string
    "frac dfrac tfrac cfrac binom dbinom tbinom sqrt genfrac
     over atop choose brack brace limits nolimits displaylimits
     displaystyle textstyle scriptstyle scriptscriptstyle
     left right middle big Big bigg Bigg bigl bigr Bigl Bigr biggl biggr
     Biggl Biggr bigm Bigm biggm Biggm lbrace rbrace lbrack rbrack
     langle rangle lceil rceil lfloor rfloor lvert rvert lVert rVert
     vert Vert backslash uparrow downarrow updownarrow Uparrow Downarrow
     Updownarrow lmoustache rmoustache ulcorner urcorner llcorner lrcorner
     text textrm textit textbf textsf texttt textnormal emph mbox
     mathrm mathit mathsf mathbb mathcal mathfrak mathtt mathnormal mathbf
     boldsymbol bm pmb mathord mathop mathbin mathrel mathopen mathclose
     mathpunct mathinner operatorname mathstrut vphantom hphantom phantom
     overbrace underbrace overline underline overrightarrow overleftarrow
     overleftrightarrow underrightarrow underleftarrow underleftrightarrow
     vec bar hat tilde dot ddot dddot ddddot check breve acute grave
     widehat widetilde mathring overset underset stackrel substack
     boxed smash vcenter llap rlap mathclap mathllap mathrlap
     quad qquad enspace thinspace medspace thickspace negthinspace
     negmedspace negthickspace dots dotsc dotsb dotsm dotsi dotso
     ddots vdots prime emptyset varnothing nabla infty surd
     varepsilon vartheta varpi varrho varsigma varphi varkappa digamma
     Upsilon aleph beth gimel daleth hbar hslash ell wp Re Im imath jmath
     forall exists nexists neg lnot top bot perp parallel nparallel
     mid nmid shortmid not ni owns subsetneq supsetneq supset supseteq
     setminus smallsetminus nsubseteq nsupseteq sqsubset sqsupset
     sqsubseteq sqsupseteq subsetneqq supsetneqq complement
     cup cap sqcup sqcap uplus land lor wedge vee bigcup bigcap bigsqcup
     biguplus bigvee bigwedge bigoplus bigotimes bigodot bigcirc bigstar
     coprod int iint iiint iiiint oint idotsint intop
     sin cos tan cot sec csc arcsin arccos arctan sinh cosh tanh coth
     log ln lg exp lim limsup liminf sup inf min max arg det gcd hom
     ker dim Pr deg bmod pmod mod pod varlimsup varliminf injlim projlim
     pm mp ast star circ bullet cdots cdotp ldotp centerdot cap cup
     otimes oplus odot oslash ominus circledast circledcirc circleddash
     boxplus boxminus boxtimes boxdot diamond Diamond bigtriangleup
     bigtriangledown triangle triangleq triangleleft triangleright
     angle measuredangle square Box blacksquare blacktriangle doteq
     sim simeq cong asymp approx approxeq propto ll gg leqq geqq leqslant
     geqslant lesssim gtrsim lessapprox gtrapprox prec preceq succ succeq
     nequiv nsim ncong nless ngtr nleq ngeq notin equiv models vdash
     dashv Vdash vDash Vvdash nvdash therefore because colon coloneqq
     eqqcolon coloneq eqcolon vcentcolon mapsto longmapsto gets
     iff implies impliedby Leftarrow Leftrightarrow longrightarrow
     longleftarrow longleftrightarrow Longrightarrow Longleftarrow
     Longleftrightarrow nearrow searrow swarrow nwarrow hookrightarrow
     hookleftarrow rightarrowtail leftarrowtail twoheadrightarrow
     leftharpoonup leftharpoondown rightharpoonup rightharpoondown
     rightleftharpoons leftrightharpoons xrightarrow xleftarrow
     leadsto rightsquigarrow curvearrowright curvearrowleft
     partial wr amalg dagger ddagger clubsuit spadesuit heartsuit
     diamondsuit flat natural sharp checkmark pounds hline hdotsfor
     cr nonumber notag tag intertext shortintertext substack"
    nil t)
   '("\\" ":" ">" "/" "|" "{" "}" "!" "," ";" " " "$" "%" "_" "#" "&"))
  "Recognized math control sequences.  Never expand arbitrary TeX macros.")

(defun codex--tex-safe-p (source)
  "Return non-nil if SOURCE consists only of permitted math tokens.
Recognize complete control sequences and literal environment names.
TeX's double-caret input notation runs before tokenization."
  (and (<= 1 (length source) 16384)
       (not (string-match-p "\\^\\^" source))
       (with-temp-buffer
         (insert source)
         (goto-char (point-min))
         (let ((case-fold-search nil) (depth 0) stack)
           (catch 'reject
             (while (not (eobp))
               (cond
                ((looking-at "\\\\\\(begin\\|end\\){\\([a-zA-Z]+\\)}")
                 (let ((name (match-string 2)))
                   (unless (and (member name codex--tex-environments)
                                (if (equal (match-string 1) "begin")
                                    (push name stack)
                                  (equal name (pop stack))))
                     (throw 'reject nil)))
                 (goto-char (match-end 0)))
                ((looking-at "\\\\\\([A-Za-z]+\\|.\\)")
                 (unless (member (match-string 1) codex--tex-commands)
                   (throw 'reject nil))
                 (goto-char (match-end 0)))
                ((eq (char-after) ?{) (cl-incf depth) (forward-char))
                ((eq (char-after) ?}) (cl-decf depth) (forward-char))
                ((looking-at-p "[\0-\10\13-\37\177\\%#$]") (throw 'reject nil))
                (t (forward-char)))
               (unless (<= 0 depth 100) (throw 'reject nil)))
             (and (zerop depth) (null stack)))))))

(defconst codex--tex-displays
  '(("equation") ("displaymath") ("align" . "aligned")
    ("alignat" . "alignedat") ("gather" . "gathered") ("multline" . "multlined"))
  "Top-level display environments and their in-box counterparts.")

(defun codex--tex-normalize (source)
  "Convert display environments and common Unicode symbols in SOURCE."
  (let ((case-fold-search nil)
        (text (string-trim source)))
    (when (string-match
           "\\`\\\\begin{\\([a-z]+\\)\\(\\*?\\)}\\(\\(?:.\\|\n\\)*\\)\\\\end{\\1\\2}\\'"
           text)
      (when-let* ((env (assoc (match-string 1 text) codex--tex-displays)))
        (let ((body (match-string 3 text)))
          (setq text
                (if (cdr env)
                    (concat "\\begin{" (cdr env) "}" body "\\end{" (cdr env) "}")
                  body)))))
    (setq text (replace-regexp-in-string "[ \t\r\n]+" " " text))
    (replace-regexp-in-string
     "[^[:ascii:]]"
     (lambda (symbol)
       (or (cdr (assoc symbol '(("−" . "-") ("ℝ" . "\\mathbb{R}") ("ℤ" . "\\mathbb{Z}")
                                ("ℕ" . "\\mathbb{N}") ("ℚ" . "\\mathbb{Q}") ("ℂ" . "\\mathbb{C}")
                                ("∅" . "\\emptyset ") ("∣" . "\\mid ") ("∉" . "\\notin "))))
           (when-let* ((entry (rassoc symbol codex--math-symbols)))
             (concat "\\" (car entry) " "))
           symbol))
     text t t)))

(defun codex--tex-document (source display)
  "Build a math-only document from SOURCE, using DISPLAY style if requested."
  (when (<= (length source) 16384)
    (setq source (codex--tex-normalize source)))
  (when (codex--tex-safe-p source)
    (concat "\\documentclass[10pt]{article}\n"
            "\\usepackage{mathtools,amssymb,bm}\n\\nofiles\n\\pagestyle{empty}\n"
            "\\begin{document}\n\\setbox0=\\hbox{\\("
            (if display "\\displaystyle " "\\textstyle ")
            source "\\)}\n\\typeout{CODEX-MATH:\\the\\ht0:\\the\\dp0}\n"
            "\\shipout\\box0\n\\end{document}\n")))

;; Serialize subprocesses across sessions and coalesce repeated formulas.
;; Targets are markers, not callbacks holding live buffers open.
(defvar codex--tex-queue nil)
(defvar codex--tex-running nil)
(defvar-local codex--tex-cache nil)

(defun codex--tex-request (beg key)
  "Queue the equation at BEG identified by KEY, or reuse its preview.
KEY contains the original delimited string, body and display flag."
  (unless codex--tex-cache
    (setq codex--tex-cache (make-hash-table :test #'equal)))
  (let ((result (gethash key codex--tex-cache))
        (job (assoc key codex--tex-queue)))
    (cond
     (result (codex--tex-show beg key result))
     (t
      (codex--tex-show beg key "Typesetting equation…")
      (if job
          (cl-pushnew (copy-marker beg) (cdr job) :test #'equal)
        (setq codex--tex-queue
              (nconc codex--tex-queue (list (list key (copy-marker beg))))))
      (unless codex--tex-running
        (setq codex--tex-running t)
        (run-at-time 0 nil #'codex--tex-start))))))

(defun codex--tex-current-p (marker key)
  "Check that MARKER still identifies the original unmodified KEY."
  (when-let* ((buffer (marker-buffer marker)))
    (with-current-buffer buffer
      (let* ((beg (marker-position marker))
             (end (+ beg (length (car key)))))
        (and (<= (point-min) beg end (point-max))
             (equal (get-text-property beg 'codex-tex) key)
             (equal (buffer-substring-no-properties beg end) (car key)))))))

(defun codex--tex-start ()
  "Start the next live equation preview in a private directory."
  (let* ((job (car codex--tex-queue))
         (key (car job))
         (default-directory (file-name-as-directory temporary-file-directory))
         (exec-path (seq-filter (lambda (dir) (and dir (file-name-absolute-p dir)))
                                (default-value 'exec-path)))
         directory)
    (condition-case err
        (cond
         ((null job) (setq codex--tex-running nil))
         ((not (seq-some (lambda (mark) (codex--tex-current-p mark key)) (cdr job)))
          (codex--tex-finish nil nil))
         (t
          (let ((document (codex--tex-document (cadr key) (nth 2 key)))
                (latex (executable-find "latex"))
                (converter (executable-find "dvisvgm")))
            (cond
             ((not document)
              (codex--tex-finish nil "Outside the supported LaTeX math syntax"))
             ((not (image-type-available-p 'svg))
              (codex--tex-finish nil "LaTeX preview requires SVG support in Emacs"))
             ((not (and latex converter))
              (codex--tex-finish nil "LaTeX preview requires latex and dvisvgm on exec-path"))
             (t
              (setq directory (file-name-as-directory (make-temp-file "codex-math-" t)))
              (let ((coding-system-for-write 'utf-8-unix))
                (write-region document nil (concat directory "math.tex") nil 'silent))
              (codex--tex-process
               directory (list latex "-no-shell-escape" "-no-parse-first-line"
                               "-interaction=nonstopmode" "-halt-on-error" "math.tex")
               (lambda (output) (codex--tex-convert directory converter output))))))))
      (error (codex--tex-finish directory (error-message-string err))))))

(defun codex--tex-process (directory command callback)
  "Run COMMAND privately in DIRECTORY, delivering stdout to CALLBACK."
  (let* ((default-directory directory)
         (process-environment
          (list (concat "HOME=" directory) (concat "TMPDIR=" directory)
                "openin_any=p" "openout_any=p" "shell_escape=f"
                "MKTEXPK=0" "MKTEXTFM=0" "MKTEXMF=0" "MKTEXFMT=0"
                (concat "PATH=" (file-name-directory (car command)) ":/usr/bin:/bin")))
         (output "") timer problem
         (proc
          (make-process
           :name "codex-math" :command command :noquery t :connection-type 'pipe
           :coding 'utf-8-unix
           :filter (lambda (process part)
                     (if (> (+ (length output) (length part)) (* 2 1024 1024))
                         (progn
                           (setq problem "LaTeX preview exceeds the size limit")
                           (delete-process process))
                       (setq output (concat output part))))
           :sentinel
           (lambda (process _event)
             (when (memq (process-status process) '(exit signal failed))
               (when timer (cancel-timer timer))
               (condition-case err
                   (if (and (not problem) (zerop (process-exit-status process)))
                       (funcall callback output)
                     (codex--tex-finish
                      directory
                      (or problem
                          (and (string-match "^! \\(.+\\)" output) (match-string 1 output))
                          (format "%s failed to typeset the equation"
                                  (file-name-nondirectory (car command))))))
                 (error (codex--tex-finish directory (error-message-string err)))))))))
    (setq timer (run-at-time 8 nil
                             (lambda ()
                               (when (process-live-p proc)
                                 (setq problem "LaTeX preview timed out")
                                 (delete-process proc)))))
    proc))

(defun codex--tex-convert (directory converter output)
  "Read box metrics from OUTPUT and run CONVERTER in DIRECTORY."
  (unless (and (not (string-match-p "Missing character:" output))
               (string-match "CODEX-MATH:\\([0-9.]+\\)pt:\\([0-9.]+\\)pt" output))
    (error "LaTeX could not typeset all characters"))
  (let* ((height (string-to-number (match-string 1 output)))
         (depth (string-to-number (match-string 2 output)))
         (ascent (round (* 100 height) (max 0.01 (+ height depth)))))
    (codex--tex-process
     directory
     (list converter "--no-fonts" "--no-specials" "--no-mktexmf" "--cache=none"
           "--exact-bbox" "--verbosity=0" "--stdout" "math.dvi")
     (lambda (svg)
       (unless (string-match "<svg [^>]*width=['\"]\\([0-9.]+\\)pt['\"] height=['\"]\\([0-9.]+\\)pt" svg)
         (error "Invalid LaTeX preview"))
       (let ((width (string-to-number (match-string 1 svg)))
             (h (string-to-number (match-string 2 svg))))
         (unless (and (< 0 width 10000) (< 0 h 2000) (< (/ h width) 100))
           (error "Invalid LaTeX preview dimensions"))
         (codex--tex-finish directory (list svg width ascent)))))))

(defun codex--tex-finish (directory result)
  "Discard DIRECTORY and publish RESULT to the still-current targets."
  (let ((job (pop codex--tex-queue)))
    (unwind-protect
        (progn
          (when directory
            (condition-case err
                (progn
                  (dolist (name '("math.tex" "math.log" "math.dvi"))
                    (let ((file (concat directory name)))
                      (when (file-exists-p file) (delete-file file))))
                  (delete-directory directory))
              (file-error (display-warning 'codex (error-message-string err)))))
          (dolist (mark (cdr job))
            (when (and result (codex--tex-current-p mark (car job)))
              (with-current-buffer (marker-buffer mark)
                (when codex--tex-cache
                  (when (>= (hash-table-count codex--tex-cache) 128)
                    (clrhash codex--tex-cache))
                  (puthash (car job) result codex--tex-cache)
                  (codex--tex-show (marker-position mark) (car job) result))))))
      (if codex--tex-queue
          (run-at-time 0 nil #'codex--tex-start)
        (setq codex--tex-running nil)))))

(defun codex--tex-show (beg key result)
  "Display RESULT at BEG for KEY, keeping source text intact."
  (let ((end (+ beg (length (car key)))))
    (with-silent-modifications
      ;; Keep metrics on visible equations even after cache eviction.
      (when (consp result)
        (put-text-property beg end 'codex-tex-result result))
      (put-text-property beg end 'display
                         (unless (stringp result)
                           (condition-case err
                               (codex--tex-image result)
                             (error (setq result (error-message-string err)) nil))))
      (put-text-property beg end 'help-echo
                         (if (stringp result) result (car key))))))

(defun codex--tex-image (result)
  "Size SVG RESULT to the current typeface and available window width."
  (pcase-let* ((`(,svg ,width ,ascent) result)
               (window (or (get-buffer-window (current-buffer) t) (selected-window)))
               (frame (window-frame window))
               (limit (- (window-body-width window t) (* 3 (frame-char-width frame))))
               (pixels (max 1 (min limit (round (* width 0.1 (frame-char-height frame))))))
               (rgb (color-values (face-foreground 'default frame t) frame))
               (ink (apply #'format "#%02x%02x%02x" (mapcar (lambda (v) (/ v 257)) rgb))))
    (create-image (replace-regexp-in-string "<svg " (concat "<svg fill='" ink "' ") svg t t)
                  'svg t :width pixels :scale 1.0 :ascent ascent :margin '(1 . 1))))

(defun codex--tex-render-region (beg end &optional resize)
  "Typeset complete formulas between BEG and END or RESIZE their images."
  (let ((pos beg))
    (while (setq pos (text-property-not-all pos end 'codex-tex nil))
      (let* ((key (get-text-property pos 'codex-tex))
             (next (+ pos (length (car key)))))
        (when (<= next end)
          (if resize
              (when-let* ((result (get-text-property pos 'codex-tex-result)))
                (codex--tex-show pos key result))
            (codex--tex-request pos key)))
        (setq pos (min next end))))))

(provide 'codex-math-tex)
;;; codex-math-tex.el ends here
