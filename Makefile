MAKEFLAGS += --silent
.PHONY: generate build build-all build-all-fresh build-order check test test-image test-image-runner test-image-run

# The containers run as the user who calls make, so that the files they write belong to them. In rootless Docker,
# root in the container already is that user. sh replaces the entrypoint of webdevops/php, which would switch to root.
comma := ,
ROOTLESS = $(findstring rootless,$(shell docker info --format '{{.SecurityOptions}}' 2>/dev/null))
USER_ID = $(shell id -u):$(shell id -g)
DOCKER_USER = $(if $(ROOTLESS),,--user $(USER_ID))
GOSU = $(if $(ROOTLESS),,gosu $(USER_ID))
# git trusts the checkout without a write to a .gitconfig
GIT_TRUST = -e GIT_CONFIG_COUNT=1 -e GIT_CONFIG_KEY_0=safe.directory -e GIT_CONFIG_VALUE_0=/app

# Installs the PHP tools of ci/ and writes every generated file, in webdevops/php:8.4-alpine
generate:
	docker run --rm $(DOCKER_USER) -e COMPOSER_HOME=/tmp/composer -v "$(CURDIR)":/app -w /app --entrypoint sh webdevops/php:8.4-alpine -c 'composer install --working-dir=ci && ci/console generate'

# Builds docker/<IMAGE>/<TAG> as webdevops/<IMAGE>:<TAG>, e.g. make build IMAGE=php-nginx TAG=8.5
# With DEPS=1, parent images from this repository (FROM webdevops/...) are built first, e.g.
# make build IMAGE=php-nginx-dev TAG=8.5 DEPS=1. PIE takes a GitHub token from COMPOSER_AUTH, see "PHP extension builds"
# in CONTRIBUTING.md.
# The generated Dockerfiles use "--mount=type=secret,env=", which the BuildKit of older Docker daemons does not know.
# This pulls a current Dockerfile frontend; set BUILD_SYNTAX to another frontend image if needed.
BUILD_SYNTAX ?= docker/dockerfile:1
# Label of local builds; ./push-local.sh publishes the images that carry it.
LOCAL_BUILD_LABEL ?= com.webdevops.local-build=true

ifneq ($(filter build,$(MAKECMDGOALS)),)
ifeq ($(and $(IMAGE),$(TAG)),)
$(error Name the image and tag to build, e.g. make build IMAGE=php-nginx TAG=8.5)
endif
endif

build:
	test -f "docker/$(IMAGE)/$(TAG)/Dockerfile" || { echo "docker/$(IMAGE)/$(TAG)/Dockerfile does not exist, run make generate" >&2; exit 1; }
	$(if $(DEPS),parent="$$(sed -n 's#^FROM webdevops/\([^:]*\):\(.*\)$$#\1/\2#p' "docker/$(IMAGE)/$(TAG)/Dockerfile" | head -n 1)"; \
	if [ -n "$$parent" ] && [ -f "docker/$$parent/Dockerfile" ]; then \
		$(MAKE) --no-print-directory build DEPS=1 IMAGE="$${parent%/*}" TAG="$${parent#*/}" || exit 1; \
	fi)
	echo "Building webdevops/$(IMAGE):$(TAG)"
	flags=""; \
	$(if $(FRESH),from="$$(sed -n 's#^FROM \(.*\)$$#\1#p' "docker/$(IMAGE)/$(TAG)/Dockerfile" | head -n 1)"; \
	if [ "$${from#webdevops/}" = "$$from" ]; then docker pull "$$from" || exit 1; flags="--no-cache"; fi;) \
	docker build $$flags --label "$(LOCAL_BUILD_LABEL)" --build-arg BUILDKIT_SYNTAX=$(BUILD_SYNTAX) $(if $(COMPOSER_AUTH),--secret id=COMPOSER_AUTH$(comma)env=COMPOSER_AUTH) -t "webdevops/$(IMAGE):$(TAG)" "docker/$(IMAGE)/$(TAG)"

# Builds every image of docker/ in dependency order (parents from this repository first), see build-order.
# ONLY="php php-apache" restricts it to these images, EXCLUDE removes images (by default the build environment, which
# is built separately), KEEP_GOING=1 continues after a failed image and lists the failures at the end.
EXCLUDE ?= dockerfile-build-env
# FRESH=1 (or make build-all-fresh) also pulls the upstream images (php:*, ubuntu, alpine; not webdevops/toolbox, which is
# built locally) and builds the images on top of them without cache, so that new PHP versions and the OS package upgrades of the build arrive. Images on top of an image
# of this repository keep the cache; they are rebuilt anyway when their parent changed.

# Prints "<image> <tag>" for each image directory of docker/, parents before their children
build-order:
	for f in docker/*/*/Dockerfile; do \
		d="$${f%/Dockerfile}"; tag="$${d##*/}"; img="$${d%/*}"; img="$${img##*/}"; \
		case " $(ONLY) " in "  ") ;; *" $$img "*) ;; *) continue ;; esac; \
		case " $(EXCLUDE) " in *" $$img "*) continue ;; esac; \
		depth=0; cur="$$f"; \
		if [ "$$img" = toolbox ]; then depth=-1; fi; \
		while p="$$(sed -n 's#^FROM webdevops/\([^:]*\):\(.*\)$$#\1/\2#p' "$$cur" | head -n 1)"; [ -n "$$p" ] && [ -f "docker/$$p/Dockerfile" ]; do \
			depth=$$((depth + 1)); cur="docker/$$p/Dockerfile"; \
		done; \
		echo "$$depth $$img $$tag"; \
	done | sort -n -k1,1 -s | cut -d' ' -f2-

build-all:
	failed=""; \
	for entry in $$($(MAKE) --no-print-directory build-order | tr ' ' ':'); do \
		img="$${entry%%:*}"; tag="$${entry#*:}"; \
		if ! $(MAKE) --no-print-directory build IMAGE="$$img" TAG="$$tag"; then \
			if [ -z "$(KEEP_GOING)" ]; then exit 1; fi; \
			failed="$$failed $$img:$$tag"; \
		fi; \
	done; \
	if [ -n "$$failed" ]; then echo "Failed images:$$failed" >&2; exit 1; fi

build-all-fresh:
	$(MAKE) --no-print-directory build-all FRESH=1

# Installs the PHP tools of ci/ and checks the PHP code in ci/ with GrumPHP. Only apk runs as root, for the "file"
# command of GrumPHP's BOM check.
check:
	docker run --rm $(GIT_TRUST) -e COMPOSER_HOME=/tmp/composer -v "$(CURDIR)":/app -w /app/ci --entrypoint sh webdevops/php:8.4-alpine -c 'apk add --no-cache file >/dev/null && exec $(GOSU) sh -c "composer install && vendor/bin/grumphp run --no-interaction"'

# Runs only the PHPUnit tests of ci/
test:
	docker run --rm $(DOCKER_USER) -e COMPOSER_HOME=/tmp/composer -v "$(CURDIR)":/app -w /app/ci --entrypoint sh webdevops/php:8.4-alpine -c 'composer install && vendor/bin/phpunit'

# Runs the image tests of IMAGE (webdevops/<image>:<tag>) against a container of REFERENCE, by default IMAGE itself,
# e.g. make test-image IMAGE=webdevops/php-nginx:8.5 REFERENCE=my-build. The tests run in a container of
# ci/image-tests/Dockerfile, which starts the container of the image through the Docker socket. test-image builds that
# runner first; test-image-run uses the runner that is already there, as the CI does after loading it with docker load.
DOCKER_SOCKET ?= $(if $(ROOTLESS),$(patsubst unix://%,%,$(shell docker context inspect --format '{{.Endpoints.docker.Host}}' 2>/dev/null)),/var/run/docker.sock)
ifneq ($(filter test-image test-image-run,$(MAKECMDGOALS)),)
ifeq ($(IMAGE),)
$(error Name the image to test, e.g. make test-image IMAGE=webdevops/php-nginx:8.5)
endif
endif

test-image: test-image-runner
	@$(MAKE) --no-print-directory test-image-run

test-image-runner:
	docker build --quiet --tag webdevops-image-tests --file ci/image-tests/Dockerfile . >/dev/null

test-image-run:
	docker run --rm --volume "$(DOCKER_SOCKET)":/var/run/docker.sock webdevops-image-tests $(IMAGE) $(if $(REFERENCE),--reference $(REFERENCE))
