APP := build/Build/Products/Debug/Muxify.app
RELEASE_APP := build/Build/Products/Release/Muxify.app
INSTALL_DIR ?= /Applications
# Ad-hoc by default, and make install-mac re-signs with a local self-signed
# certificate. Name a certificate and its team to sign every build instead.
# A certificate lets macOS keep Local Network, Accessibility and Input
# Monitoring grants across rebuilds.
MUXIFY_SIGN_IDENTITY ?= -
MUXIFY_DEVELOPMENT_TEAM ?=
# xcodebuild passes the terminal width to clang as -fmessage-length, and clang
# puts it in each SDK module's hash. A build after a terminal resize then plans
# two variants of each module in build/ and fails with "unexpected variant
# during dependency scanning". A fixed length makes the hash the same.
XCODEBUILD_SETTINGS := diagnostic_message_length=0
# More settings for the xcodebuild of make build and make test, empty unless the caller names some. CI turns on
# Xcode's compilation cache with it.
XCODEBUILD_EXTRA_SETTINGS ?=
# The xcodebuild test run of make test and make test-stress. xcodebuild gives a test only the variables named
# TEST_RUNNER_<name>, as <name>; env leads so that make test-stress can run the whole line under its CPU hog.
# A test that runs longer than its execution time allowance, 120 s unless it sets its own, fails with xcodebuild's
# timeout report, and the other tests go on (docs/testing.md). MUXIFY_RUNTIME_DIR keeps every test's Approval rendezvous
# out of the user's /tmp/muxify-<uid>; a test that needs a socket there names a shorter folder of its own.
# AG_ASYNC_LAYOUTS=0: SwiftUI's AttributeGraph learns how to compare the values of a view type on a background thread,
# and until it knows, it takes each new value of that type as changed and runs its body without `==`. In a new test
# process under load, a card type's layout can come after the test counted the bodies, and every card then runs. With
# 0, the first comparison builds the layout, so a test that counts bodies sees what the app sees once it has started.
XCODEBUILD_TEST = env TEST_RUNNER_MUXIFY_REQUIRE_TMUX="$$MUXIFY_REQUIRE_TMUX" TEST_RUNNER_MUXIFY_TEST_TIME_SCALE="$$MUXIFY_TEST_TIME_SCALE" \
	TEST_RUNNER_MUXIFY_RUNTIME_DIR="$(CURDIR)/build/test-runtime" TEST_RUNNER_AG_ASYNC_LAYOUTS=0 \
	xcodebuild -project Muxify.xcodeproj -scheme Muxify -configuration Debug -destination "platform=macOS,arch=arm64" \
	-derivedDataPath build -clonedSourcePackagesDirPath build/SourcePackages $(XCODEBUILD_SETTINGS) $(XCODEBUILD_EXTRA_SETTINGS) \
	-test-timeouts-enabled YES -default-test-execution-time-allowance 120 test
# The iterations of make test-stress and of make test-linux STRESS=1 (docs/testing.md).
STRESS_ITERATIONS ?= 5
STRESS_ONLY ?=

.PHONY: all setup tools project build test test-scripts test-swift bench-git test-stress test-linux test-live-linux test-release local-check test-update sparkle release-secrets verify verify-all verify-gate full-run full-run-status run install-mac release publish host-cli host-cli-linux host-cli-darwin clean

all: build

setup: tools
	@patch="$$(shasum -a 256 scripts/ghostty-patches/host-managed-io.patch | cut -d' ' -f1)"; \
	if [ ! -f vendor/ghostty/lib/libghostty.a ] || \
	    [ ! -f vendor/ghostty/include/ghostty.h ] || \
	    ! grep -qsE "\"patch\": \"($$patch|unknown)\"" vendor/ghostty/build-info.json || \
	    [ ! -f vendor/ghostty/resources/terminfo/78/xterm-ghostty ] || \
	    [ ! -d vendor/ghostty/resources/ghostty/themes ] || \
	    [ ! -f vendor/ghostty/resources/ghostty/shell-integration/zsh/ghostty-integration ]; then \
		./scripts/setup-ghostty.sh; \
	fi

tools:
	command -v xcodegen >/dev/null || brew install xcodegen

project: setup
	xcodegen generate --quiet

build: project
	xcodebuild -project Muxify.xcodeproj -scheme Muxify -configuration Debug -destination "platform=macOS,arch=arm64" \
		-derivedDataPath build -clonedSourcePackagesDirPath build/SourcePackages $(XCODEBUILD_SETTINGS) $(XCODEBUILD_EXTRA_SETTINGS) -quiet CODE_SIGN_IDENTITY="$(MUXIFY_SIGN_IDENTITY)" DEVELOPMENT_TEAM="$(MUXIFY_DEVELOPMENT_TEAM)" build
	./scripts/unregister-build-copies.sh "$(INSTALL_DIR)" >/dev/null

# make test is make test-scripts and then make test-swift. CI runs the two in parallel jobs, so the Swift tests on the
# slow macOS runner do not wait for the scripts' tests.
test: test-scripts test-swift

# The lints and the tests of the test system's own scripts. They need no Xcode project, so CI runs them in a job that
# does not build.
test-scripts:
	./scripts/check-folder-paths.sh
	./scripts/check-palette-structure.sh
	./scripts/check-test-sleeps.sh
	./scripts/check-clock.sh
	./scripts/check-link-contracts.sh
	./scripts/check-doc-paths.sh
	# The verify runner's, the budget lint's, the sandbox's and the known-flake records' own tests (scripts/verify/test_run.py, test_budget.py, test_sandbox.py, scripts/test_known_flakes.py, scripts/test_full_run.py, scripts/test_pick_checks.py, scripts/test_flaky_issues.py, scripts/test_ghostty_setup.py). They never launch the app, so they run here, not in make verify.
	python3 -m unittest scripts.verify.test_run scripts.verify.test_budget scripts.verify.test_sandbox scripts.test_known_flakes scripts.test_full_run scripts.test_pick_checks scripts.test_flaky_issues scripts.test_ghostty_setup
	# Each e2e check names its entry of scripts/verify/catalogue.json, each entry stays within its limit, no new fixed sleep comes in, and each suite has a time limit in scripts/verify/timing.json.
	python3 -m scripts.verify.budget
	# Each known-flake record is whole, at a real test, and seen within its window (scripts/known_flakes.py).
	python3 -m scripts.known_flakes

# The macOS checks of a pull request: what CI's test and test-scripts jobs run on master, with their settings. It posts
# the result to GitHub as the status local/macos of HEAD (scripts/local_check.py), so commit, rebase and push first.
# That script is a copy from muxify-mobile: scripts/shared-scripts update local_check.py renews it.
local-check:
	MUXIFY_REQUIRE_TMUX=1 MUXIFY_TEST_TIME_SCALE=3 python3 -I scripts/local_check.py local/macos -- $(MAKE) test-release test

# The app's, MuxifyCore's and the CLI's Swift tests.
test-swift: project
	# xcodebuild's parallel output names a failed test but not why, so a failed run prints each failure's message and
	# line from the result bundle. A failed test runs twice more, here as in CI, so a local run also names a flake:
	# MUXIFY_TEST_RETRIES=<n> sets another count, and 0 turns retries off. Each test that failed and then passed is
	# named FLAKY (docs/testing.md), and fails the run unless its known-flake record (scripts/known_flakes.py) excuses it.
	retries="$${MUXIFY_TEST_RETRIES-2}"; \
	case "$$retries" in ''|*[!0-9]*) echo "MUXIFY_TEST_RETRIES is a number of retries, not $$retries" >&2; exit 2;; esac; \
	retry=; [ "$$retries" -eq 0 ] || retry="-retry-tests-on-failure -test-iterations $$((retries + 1))"; \
	status=0; $(XCODEBUILD_TEST) $$retry || status=$$?; \
	[ "$$status" -eq 0 ] || ./scripts/print-test-failures.py; \
	[ "$$retries" -eq 0 ] || ./scripts/report-flaky-tests.py || { [ "$$status" -ne 0 ] || status=1; }; \
	exit $$status

# Times the Git View's reads on each repository of REPOS="<path> <path> …": a Release build of MuxifyCore's GitBench
# runs them through the app's GitReader with the app's PATH, and prints each read's minimum and median over 5 runs and
# the sum of the reads sent on opening. It only reads, and starts no tmux.
bench-git:
	@[ -n "$(REPOS)" ] || { echo 'Name the repositories: make bench-git REPOS="<path> <path> …"' >&2; exit 2; }
	swift build -c release --package-path Packages/MuxifyCore --scratch-path build/bench-git --product GitBench
	build/bench-git/release/GitBench $(REPOS)

# make test's xcodebuild test run, without the lints and the Python unittests, with the time scale 3, a CPU hog on every
# core, twice the core count of test workers, and STRESS_ITERATIONS iterations that stop at the first failure. It never
# retries. STRESS_ONLY names one test target, class or test, as -only-testing does: MuxifyCoreTests/EventuallyTests.
test-stress: project
	export MUXIFY_TEST_TIME_SCALE=3; ./scripts/with-cpu-hog.sh $(XCODEBUILD_TEST) \
		-parallel-testing-enabled YES -parallel-testing-worker-count $$((2 * $$(sysctl -n hw.ncpu))) \
		-test-iterations $(STRESS_ITERATIONS) -run-tests-until-failure $(if $(STRESS_ONLY),-only-testing:$(STRESS_ONLY)) \
		|| { status=$$?; ./scripts/print-test-failures.py; exit $$status; }

# swift test for the CLI and MuxifyCore on Linux, in Docker (OrbStack on a Mac) with the Swift image of make host-cli,
# tmux and git, and MUXIFY_REQUIRE_TMUX=1. TEST_LINUX_PLATFORM=linux/amd64 picks another architecture than the host's.
# MUXIFY_TEST_TIME_SCALE reaches the tests as make test passes it. STRESS=1 is the stress mode: the time scale 3, a CPU
# hog in the container and STRESS_ITERATIONS runs that stop at the first failure; STRESS_FILTER passes swift test's
# --filter, and STRESS_PACKAGE (core, cli or both, the default) chooses MuxifyCore, the CLI or both.
test-linux:
	./scripts/test-linux.sh

# The live SSH tests (the Host CLI install and the phone's commands, and the SSH lanes) on a throwaway OrbStack
# machine per architecture, arm64 and amd64, deleted afterwards. Skips with a message without orb on PATH.
test-live-linux:
	./scripts/test-live-linux.sh

test-release:
	python3 -m unittest discover -s Tests/ReleaseTests -v

# Fetches the Sparkle 2 tools that scripts/sparkle-version.env pins into vendor/sparkle: sign_update and
# generate_keys from the release's archive, and sparkle-cli, built from the release's source.
sparkle:
	./scripts/setup-sparkle.sh

# Makes the release certificate and the Sparkle EdDSA key pair in a fresh folder, writes the public key into
# scripts/sparkle-public-key.env, and prints the gh secret set commands. Sets no secret. FORCE=1 replaces a key.
release-secrets:
	./scripts/make-release-secrets.sh $(if $(FORCE),--force)

# Proves in a throwaway run directory that Sparkle's own installer updates a self-signed Release build to the
# next build from a feed on localhost, and refuses a zip signed with another EdDSA key. Never launches Muxify.
test-update:
	./scripts/prove-update.sh

ALL_SUITES := $(basename $(notdir $(wildcard scripts/verify/suites/*.py)))
# Without SUITE, every suite except the perf suites: the run before a merge, which counts for the gate. The perf suites
# run each alone at the end and are about half of a full run's time, so make verify-all runs them.
SUITE ?= $(filter-out perf_%,$(ALL_SUITES))

# Runs the suites, then the gate. With SUITE= naming some suites it is a subset run, which never satisfies the gate.
# Each run checks the checks of a suite in a random order. ARGS="--seed N" repeats the order of the run with seed N,
# and ARGS="--repeat N" runs the selection N times.
verify: build
	python3 -m scripts.verify.run $(ARGS) $(SUITE); status=$$?; ./scripts/unregister-build-copies.sh "$(INSTALL_DIR)" >/dev/null; exit $$status

# Every suite, the perf suites too. make full-run runs it on master, on an idle Mac.
verify-all: build
	python3 -m scripts.verify.run $(ARGS) $(ALL_SUITES); status=$$?; ./scripts/unregister-build-copies.sh "$(INSTALL_DIR)" >/dev/null; exit $$status

# Passes only when the last full make verify passed on this exact tree.
verify-gate:
	python3 -m scripts.verify.gate

# The full run of master, started by hand: every suite on the newest origin/master, in a checkout of its own. It opens
# the issue "Full verify failed on master" on a failure, and exits with 75 when an agent's make verify kept it waiting.
# Run it as a background task. make full-run-status says how old the last one is.
full-run:
	bash scripts/full-run.sh

# Prints the age of the last full run, its commit, the commits of origin/master after it, and passed or failed. It
# ends with a line that says to propose make full-run to the human when the run is more than 24 hours old or missing.
# It informs and always exits 0.
full-run-status:
	@python3 -I scripts/full_run_status.py

# CONFIG=path/to/config.yaml starts a new copy of the app with that Config, through MUXIFY_CONFIG.
run: build
	$(if $(CONFIG),open -n --env "MUXIFY_CONFIG=$(if $(filter ~%,$(CONFIG)),$(CONFIG),$(abspath $(CONFIG)))" $(APP),open $(APP))

# The Host CLI assets in build/host-cli: static Linux binaries built in Docker (scripts/host-cli-version.env pins it),
# a release Mac binary, and the version line that all three print. CI builds each part on its own runner:
# host-cli-linux needs only Docker, host-cli-darwin only the Mac's Swift.
host-cli:
	./scripts/build-host-cli.sh

host-cli-linux:
	./scripts/build-host-cli.sh linux

host-cli-darwin:
	./scripts/build-host-cli.sh darwin

# TAG=tip (the default) packages a Tip Build, TAG=vX.Y.Z or vX.Y.Z-beta.N a Release, into build/releases/<tag>.
# It signs with the identity MUXIFY_RELEASE_IDENTITY names, from the unlocked keychain MUXIFY_RELEASE_KEYCHAIN.
release:
	./scripts/package-release.sh "$(or $(TAG),tip)"

# Starts the publish of COMMIT=<a commit of master>, the newest without one, as a Tip Build with the Host CLI. It shows
# the risks of the commit first, and asks, unless the commit is good-to-ship. CI publishes that one by itself.
publish:
	@git fetch -q origin master
	@commit="$$(git rev-parse --verify "$(or $(COMMIT),origin/master)^{commit}")" \
		&& python3 -I scripts/release_risks.py --ask "$$commit" \
		&& gh workflow run release.yml --ref master -f commit="$$commit"

install-mac: project
	xcodebuild -project Muxify.xcodeproj -scheme Muxify -configuration Release -destination "platform=macOS,arch=arm64" \
		-derivedDataPath build -clonedSourcePackagesDirPath build/SourcePackages $(XCODEBUILD_SETTINGS) -quiet CODE_SIGN_IDENTITY="$(MUXIFY_SIGN_IDENTITY)" DEVELOPMENT_TEAM="$(MUXIFY_DEVELOPMENT_TEAM)" build
	$(if $(filter -,$(MUXIFY_SIGN_IDENTITY)),./scripts/sign-local.sh "$(RELEASE_APP)")
	rm -rf "$(INSTALL_DIR)/Muxify.app"
	cp -R "$(RELEASE_APP)" "$(INSTALL_DIR)/"
	./scripts/unregister-build-copies.sh "$(INSTALL_DIR)"

clean:
	rm -rf build Muxify.xcodeproj
