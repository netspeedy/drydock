SHELL_SCRIPTS := drydock tests/run.sh $(wildcard scripts/release/*.sh)

.PHONY: lint lint-shell lint-yaml test formula-check readme-hero

lint: lint-shell lint-yaml

lint-shell:
	shellcheck $(SHELL_SCRIPTS)
	for script in $(SHELL_SCRIPTS); do bash -n "$$script" || exit 1; done

lint-yaml:
	yamllint .github .yamllint

test:
	/bin/bash tests/run.sh

formula-check:
	bash scripts/release/check-formula.sh

readme-hero:
	uv run scripts/readme/build_readme_hero.py
