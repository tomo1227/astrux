.DEFAULT_GOAL := build

CONFIGURATION ?= Debug
DESTINATION ?= platform=macOS
IOS_DESTINATION ?= platform=iOS Simulator,name=iPhone 17
SWIFT_PATHS ?= Astrux AstruxTests tools/swift
XCODEBUILD := xcodebuild -project Astrux.xcodeproj -scheme Astrux \
	-destination "$(DESTINATION)" -derivedDataPath .build
XCODEBUILD_IOS = xcodebuild -project Astrux.xcodeproj -scheme AstruxiOS \
	-destination "$(IOS_DESTINATION)" -derivedDataPath .build/ios
.PHONY: build build_ios test test_ios run lint complex format fmt apm_ci apm_audit benchmark bench

build:
	$(XCODEBUILD) -configuration "$(CONFIGURATION)" CODE_SIGNING_ALLOWED=NO build

test:
	$(XCODEBUILD) CODE_SIGN_IDENTITY=- test

build_ios: IOS_DESTINATION = generic/platform=iOS Simulator
build_ios:
	$(XCODEBUILD_IOS) -configuration "$(CONFIGURATION)" CODE_SIGNING_ALLOWED=NO build

test_ios:
	$(XCODEBUILD_IOS) CODE_SIGN_IDENTITY=- test

run: override DESTINATION = platform=macOS
run: build
	open ".build/Build/Products/$(CONFIGURATION)/Astrux.app"

lint:
	xcrun swift-format lint --strict --recursive $(SWIFT_PATHS)
	swiftlint lint --config .swiftlint.yml $(SWIFT_PATHS)


fmt format:
	xcrun swift-format format --in-place --recursive $(SWIFT_PATHS)

apm_ci:
	apm install --policy ./apm-policy.yml --frozen

apm_audit:
	apm audit --ci --policy ./apm-policy.yml

ifneq ($(filter benchmark,$(MAKECMDGOALS)),)
benchmark_args := $(filter-out benchmark,$(MAKECMDGOALS))
ifneq ($(word 2,$(benchmark_args)),)
$(error Usage: make benchmark [frame-count])
endif
benchmark_nondigits := $(subst 0,,$(subst 1,,$(subst 2,,$(subst 3,,$(subst 4,,$(subst 5,,$(subst 6,,$(subst 7,,$(subst 8,,$(subst 9,,$(benchmark_args)))))))))))
ifneq ($(benchmark_nondigits),)
$(error Frame count must be a positive integer)
endif
ifneq ($(benchmark_args),)
.PHONY: $(benchmark_args)
$(benchmark_args):
	@:
endif
endif

benchmark: benchmark_count := $(if $(benchmark_args),$(benchmark_args),5)
benchmark: SHELL := /bin/bash
benchmark:
	@set -e -o pipefail; \
	temp=$$(mktemp benchmarks/.benchmark.XXXXXXXX); \
	trap 'rm -f "$$temp"' EXIT; \
	benchmarks/benchmark-raw-stack.sh \
	  --directory "$$HOME/Desktop/astral" \
	  --algorithms mean,weightedMean,median,max,min,sum,percentile,sigma,kappaSigmaClipping,percentileClipMean,madClipMean,medianSigmaClipMean,winsorizedSigmaClipMean,linearFitClipMean,generalizedESDMean,minHorizonNoise,maxHorizonAccuracy \
	  --counts "$(benchmark_count)" --runs 1 | \
	awk 'BEGIN { OFS=","; print "Algorithm,Prepare (s),Stack (s),CPU (s),Peak (MiB)" } NR > 1 && NF == 7 { print $$1,$$4,$$5,$$6,$$7 }' > "$$temp"; \
	mv -f "$$temp" "benchmarks/benchmark-$(benchmark_count).csv"; \
	echo "Saved benchmarks/benchmark-$(benchmark_count).csv"

bench:
	benchmarks/benchmark-raw-stack.sh \
	  --directory "$$HOME/Desktop/astral" \
	  --algorithms sum \
	  --counts 20 --runs 1
