;;; minh/pulsar/config.el --- Description -*- lexical-binding: t; -*-

(declare-function pulsar-resolve-function-aliases "ext:pulsar")

(with-eval-after-load 'pulsar

  (setq pulsar-pulse t
        pulsar-delay 0.03
        pulsar-iterations 10
        pulsar-face 'ansi-color-blue
        pulsar-highlight-face 'pulsar-blue
        ;; Otherwise every `pulsar-mode' activation scans all symbols.
        pulsar-resolve-pulse-function-aliases nil)

  (dolist (func (append '(+lookup/definition
                          +lookup/implementations)
                        (mapcar (lambda (n) (intern (format "+workspace/switch-to-%d" n)))
                                (number-sequence 0 8))
                        '(kill-current-buffer
                          evil-jump-backward
                          evil-jump-forward
                          evil-jump-item
                          evil-window-down
                          evil-window-up
                          evil-window-left
                          evil-window-right
                          evil-window-top
                          evil-window-middle
                          evil-window-bottom
                          find-file
                          consult-bookmark
                          keyboard-quit
                          evil-switch-to-windows-last-buffer)))
    (add-to-list 'pulsar-pulse-functions func))

  (pulsar-resolve-function-aliases))

(add-hook 'doom-first-input-hook #'pulsar-global-mode)
