EMACS ?= emacs
APHELEIA_DIR ?=

.PHONY: test test-apheleia check clean

test:
	$(EMACS) -Q --batch -L . -L test \
	  --eval '(setq load-prefer-newer t)' -l test/style-policy-test.el \
	  -f ert-run-tests-batch-and-exit

test-apheleia:
	@[ -n "$(APHELEIA_DIR)" ] || \
	  { echo "Set APHELEIA_DIR to an Apheleia source checkout"; exit 2; }
	$(EMACS) -Q --batch -L . -L test -L "$(APHELEIA_DIR)" \
	  --eval '(setq load-prefer-newer t)' \
	  -l test/style-policy-apheleia-integration-test.el \
	  -f ert-run-tests-batch-and-exit

check:
	$(EMACS) -Q --batch -L . --eval \
	  '(progn (require (quote bytecomp)) \
	     (setq byte-compile-error-on-warn t) \
	     (byte-compile-file "style-policy.el"))'

clean:
	rm -f style-policy.elc
