# Mankai gems monorepo. Run `make` (or `make help`) to list the targets.
#
# Targets are namespaced with "/" and live in tasks/Makefile.<namespace>. Pass settings like
# function arguments, e.g. `make test/jobs-sql DATABASE_URL=postgres:///mankai_jobs_test`.

SHELL := /bin/bash
BUNDLE ?= bundle
GEM ?= gem
PKG_DIR ?= pkg
GEMS ?= mankai-id mankai-jobs mankai-jobs-sql mankai-cache mankai-cache-sql mankai-sockets mankai-sockets-sql mankai-workflows mankai-workflows-sql

# The first rule is make's default goal, so it must come before the included task files.
default: help

-include tasks/Makefile.*

.PHONY: default all deps build install help

## Install dependencies, lint, and run the SQLite-backed test suites
all: deps lint/all test/all

## Install the gems' dependencies, and the demo app's
deps:
	@$(BUNDLE) install
	@cd examples/demo_app && $(BUNDLE) install

## Build the gems into pkg/ (PKG_DIR)
build:
	@scripts/build-gems $(PKG_DIR) $(GEMS)

## Install the built gems into the current Ruby
install: build
	@$(GEM) install --local $(PKG_DIR)/*.gem

## This help screen
help:
	@printf "Available targets:\n\n"
	@awk '/^[a-zA-Z\-\_0-9%:\\]+/ { \
	  helpMessage = match(lastLine, /^## (.*)/); \
	  if (helpMessage) { \
	    helpCommand = $$1; \
	    helpMessage = substr(lastLine, RSTART + 3, RLENGTH); \
	    gsub("\\\\", "", helpCommand); \
	    gsub(":+$$", "", helpCommand); \
	    printf "  \x1b[32;01m%-35s\x1b[0m %s\n", helpCommand, helpMessage; \
	  } \
	} \
	{ lastLine = $$0 }' $(MAKEFILE_LIST) | sort -u
	@printf "\n"
