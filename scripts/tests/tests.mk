# Test ownership and tier selection. 'scripts/init.mk' loads this module when
# the root Makefile runs.

# ==============================================================================

# A prerequisite's verdict cannot describe the complete Make aggregate. Every
# registered test target runs, so one failure does not hide another.
ifneq ($(filter test test-slow test-all,$(MAKECMDGOALS)),)
unexport QUALITY_GATE_RESULT_FILE
MAKEFLAGS += --keep-going
endif

test: test-template-fast test-bash-fast

test-slow: test-template-slow test-bash-slow # Run slow tests @Quality

test-all: # Run fast and slow tests, continuing after failures @Quality
	echo "Selecting both fast and slow test tiers (no tier exclusions overall)"
	$(MAKE) -C "$(CURDIR)" -f "$(MAKE_ENTRY_POINT)" test test-slow

test-template-fast: # Run fast template Bash suites @Quality
	cd "$(REPOSITORY_ROOT_DIR)"
	unset -v QUALITY_GATE_RESULT_FILE
	TEST_OWNER=template TEST_TIER=fast ./scripts/tests/run-test-suites.sh

test-template-slow: # Run slow template Bash suites @Quality
	cd "$(REPOSITORY_ROOT_DIR)"
	unset -v QUALITY_GATE_RESULT_FILE
	TEST_OWNER=template TEST_TIER=slow ./scripts/tests/run-test-suites.sh

test-bash-fast: # Run fast repository Bash suites @Quality
	cd "$(REPOSITORY_ROOT_DIR)"
	unset -v QUALITY_GATE_RESULT_FILE
	TEST_OWNER=repository TEST_TIER=fast ./scripts/tests/run-test-suites.sh

test-bash-slow: # Run slow repository Bash suites @Quality
	cd "$(REPOSITORY_ROOT_DIR)"
	unset -v QUALITY_GATE_RESULT_FILE
	TEST_OWNER=repository TEST_TIER=slow ./scripts/tests/run-test-suites.sh

test-quality-gate: # Run fast tests and publish one verdict for the agent quality gate @Quality
	cd "$(REPOSITORY_ROOT_DIR)"
	./scripts/tests/run-gate-tests.sh "$(MAKE)" -C "$(CURDIR)" -f "$(MAKE_ENTRY_POINT)"

# ==============================================================================

${VERBOSE}.SILENT: \
	test-all \
	test-bash-fast \
	test-bash-slow \
	test-quality-gate \
	test-template-fast \
	test-template-slow \
