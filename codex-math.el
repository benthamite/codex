;;; codex-math.el --- Terminal math for Codex replies -*- lexical-binding: t; -*-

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
;; Render the subset of TeX used in terminal replies without running TeX.
;; Unknown or incomplete expressions stay literal, including their delimiters.

;;; Code:
(require 'cl-lib)
(require 'seq)
(require 'subr-x)

(defconst codex--math-symbols
  '(("alpha" . "α") ("beta" . "β") ("gamma" . "γ") ("delta" . "δ")
    ("epsilon" . "ε") ("zeta" . "ζ") ("eta" . "η") ("theta" . "θ")
    ("iota" . "ι") ("kappa" . "κ") ("lambda" . "λ") ("mu" . "μ")
    ("nu" . "ν") ("xi" . "ξ") ("pi" . "π") ("rho" . "ρ") ("sigma" . "σ")
    ("tau" . "τ") ("upsilon" . "υ") ("phi" . "φ") ("chi" . "χ")
    ("psi" . "ψ") ("omega" . "ω") ("Gamma" . "Γ") ("Delta" . "Δ")
    ("Theta" . "Θ") ("Lambda" . "Λ") ("Xi" . "Ξ") ("Pi" . "Π")
    ("Sigma" . "Σ") ("Phi" . "Φ") ("Psi" . "Ψ") ("Omega" . "Ω")
    ("times" . "×") ("cdot" . "·") ("div" . "÷") ("pm" . "±")
    ("leq" . "≤") ("le" . "≤") ("geq" . "≥") ("ge" . "≥")
    ("ne" . "≠") ("neq" . "≠") ("approx" . "≈") ("equiv" . "≡")
    ("infty" . "∞") ("partial" . "∂") ("nabla" . "∇") ("sum" . "∑")
    ("prod" . "∏") ("int" . "∫") ("in" . "∈") ("notin" . "∉")
    ("cap" . "∩") ("cup" . "∪") ("subset" . "⊂") ("subseteq" . "⊆")
    ("forall" . "∀") ("exists" . "∃") ("to" . "→") ("rightarrow" . "→")
    ("leftarrow" . "←") ("Rightarrow" . "⇒") ("leftrightarrow" . "↔")
    ("ldots" . "…") ("cdots" . "⋯") ("left" . "") ("right" . "")
    ("," . " ") (";" . " ") (" " . " ") ("quad" . " ") ("qquad" . "  ")
    ("!" . "") ("{" . "{") ("}" . "}") ("%" . "%") ("_" . "_")
    ("$" . "$") ("#" . "#") ("&" . "&"))
  "TeX commands with direct terminal equivalents.")

(defun codex--math-render (source display)
  "Return terminal text for math SOURCE, or nil for literal TeX.
DISPLAY allows stacked fractions, limits and annotated underbraces."
  (catch 'codex-math-literal
    (with-temp-buffer
      (insert (string-join (split-string source) " "))
      (goto-char (point-min))
      (let ((result (codex--math-read display 0)))
        (when (and (eobp) (not (string-blank-p result))) result)))))

(defun codex--math-read (display depth)
  "Read an expression up to a closing brace at DEPTH with DISPLAY layout."
  (when (> depth 32) (throw 'codex-math-literal nil))
  (let (parts)
    (while (not (or (eobp) (eq (char-after) ?})))
      (push (codex--math-atom display depth) parts))
    (if (and display (seq-some #'consp parts))
        (codex--math-stack (nreverse parts))
      (apply #'concat (nreverse parts)))))

(defun codex--math-atom (display depth)
  "Read one atom at DEPTH, permitting stacked forms when DISPLAY is non-nil."
  (when (or (> depth 32) (eobp)) (throw 'codex-math-literal nil))
  (let ((c (char-after)))
    (forward-char)
    (pcase c
      (?{ (prog1 (codex--math-read nil (1+ depth))
            (if (eq (char-after) ?}) (forward-char)
              (throw 'codex-math-literal nil))))
      (?} (throw 'codex-math-literal nil))
      (?\\ (codex--math-command display (1+ depth)))
      ((or ?_ ?^) (codex--math-script c (codex--math-argument (1+ depth))))
      (_ (char-to-string c)))))

(defun codex--math-argument (depth)
  "Read one braced group or single argument at DEPTH."
  (skip-chars-forward " ")
  (codex--math-atom nil depth))

(defconst codex--math-accents
  '(("bar" . "\u0304") ("overline" . "\u0305") ("vec" . "\u20d7")
    ("hat" . "\u0302") ("widehat" . "\u0302") ("tilde" . "\u0303")
    ("widetilde" . "\u0303") ("dot" . "\u0307") ("ddot" . "\u0308"))
  "Combining accents for single characters in a text terminal.")

(defun codex--math-command (display depth)
  "Read a command after a backslash at DEPTH, with DISPLAY layout."
  (let ((start (point)))
    (when (zerop (skip-chars-forward "a-zA-Z"))
      (if (eobp) (throw 'codex-math-literal nil) (forward-char)))
    (let ((name (buffer-substring-no-properties start (point))))
      (cond
       ((member name '("text" "mathrm" "operatorname"))
        (codex--math-argument depth))
       ((assoc name codex--math-accents)
        (let ((base (codex--math-argument depth)))
          (unless (= (length base) 1) (throw 'codex-math-literal nil))
          (concat base (cdr (assoc name codex--math-accents)))))
       ((equal name "mathbb")
        (or (cdr (assoc (codex--math-argument depth)
                        '(("R" . "ℝ") ("N" . "ℕ") ("Q" . "ℚ") ("Z" . "ℤ") ("C" . "ℂ"))))
            (throw 'codex-math-literal nil)))
       ((equal name "sqrt")
        (when (eq (char-after) ?\[) (throw 'codex-math-literal nil))
        (concat "√(" (codex--math-argument depth) ")"))
       ((member name '("frac" "dfrac" "tfrac"))
        (let* ((top (codex--math-argument depth))
               (bottom (codex--math-argument depth)))
          (if display
              (list 'fraction top bottom)
            (concat "((" top ")/(" bottom "))"))))
       ((and display (equal name "underbrace"))
        (let ((term (codex--math-argument depth)))
          (skip-chars-forward " ")
          (unless (eq (char-after) ?_) (throw 'codex-math-literal nil))
          (forward-char)
          (list 'brace term (codex--math-argument depth))))
       ((and display (member name '("sum" "prod")) (eq (char-after) ?_))
        (forward-char)
        (let ((lower (codex--math-argument depth)))
          (unless (eq (char-after) ?^) (throw 'codex-math-literal nil))
          (forward-char)
          (list 'limits (codex--math-argument depth) lower (cdr (assoc name codex--math-symbols)))))
       ((member name '("sin" "cos" "tan" "log" "ln" "exp" "lim" "min" "max")) name)
       (t (or (cdr (assoc name codex--math-symbols))
              (throw 'codex-math-literal nil)))))))

(defun codex--math-script (kind text)
  "Render a script of KIND from TEXT if every character has a glyph."
  (let* ((sub (= kind ?_))
         (keys (if sub "0123456789+-=()aehijklmnoprstuvx"
                 "0123456789+-=()abcdefghijklmnoprstuvwxyz"))
         (glyphs (if sub "₀₁₂₃₄₅₆₇₈₉₊₋₌₍₎ₐₑₕᵢⱼₖₗₘₙₒₚᵣₛₜᵤᵥₓ"
                   "⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻⁼⁽⁾ᵃᵇᶜᵈᵉᶠᵍʰⁱʲᵏˡᵐⁿᵒᵖʳˢᵗᵘᵛʷˣʸᶻ"))
         (indices (mapcar (lambda (c) (cl-position c keys)) text)))
    (if (memq nil indices)
        (format "%c{%s}" kind text)
      (apply #'string (mapcar (lambda (i) (aref glyphs i)) indices)))))

(defun codex--math-stack (parts)
  "Align plain text and stacked PARTS on a common baseline."
  (let* ((above (if (seq-some (lambda (p) (memq (car-safe p) '(fraction limits))) parts) 1 0))
         (below (if (assq 'brace (seq-filter #'consp parts)) 2 1))
         (lines (make-vector (+ above below 1) nil))
         (first t))
    (dolist (part parts)
      (let* ((kind (car-safe part))
             (top (if kind (nth 1 part) part))
             (bottom (if kind (nth 2 part) ""))
             (width (max (string-width top) (string-width bottom) 1))
             (rows (pcase kind
                     ('brace (list top (codex--math-brace (string-width top)) bottom))
                     ('fraction (list top (make-string width ?─) bottom))
                     ('limits (list top (nth 3 part) bottom))
                     (_ (list top))))
             (offset (if (memq kind '(fraction limits)) 0 above)))
        (dotimes (i (length lines))
          (let* ((text (or (and (>= i offset) (nth (- i offset) rows)) ""))
                 (left (- (/ (1- width) 2) (/ (max 0 (1- (string-width text))) 2))))
            (push (concat (when (and kind (not first)) " ")
                          (make-string left ?\s) text
                          (make-string (- width left (string-width text)) ?\s))
                  (aref lines i))))
        (setq first nil)))
    (mapconcat (lambda (row) (string-trim-right (apply #'concat (nreverse row))))
               lines "\n")))

(defun codex--math-brace (width)
  "Draw a terminal underbrace spanning WIDTH columns."
  (cond ((<= width 1) "┬")
        ((= width 2) "└┘")
        (t (concat "└" (make-string (/ (- width 3) 2) ?─)
                   "┬" (make-string (/ (- width 2) 2) ?─) "┘"))))

(provide 'codex-math)
;;; codex-math.el ends here
