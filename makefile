.DEFAULT_GOAL := build

CONFIGURATION ?= Debug
DESTINATION ?= platform=macOS
SWIFT_PATHS ?= StarStacker StarStackerTests tools/swift
XCODEBUILD := xcodebuild -project StarStacker.xcodeproj -scheme StarStacker \
	-destination "$(DESTINATION)" -derivedDataPath .build
.PHONY: build test run lint complex format fmt apm_ci apm_audit

build:
	$(XCODEBUILD) -configuration "$(CONFIGURATION)" CODE_SIGNING_ALLOWED=NO build

test:
	$(XCODEBUILD) CODE_SIGN_IDENTITY=- test

run: override DESTINATION = platform=macOS
run: build
	open ".build/Build/Products/$(CONFIGURATION)/StarStacker.app"

lint:
	xcrun swift-format lint --strict --recursive $(SWIFT_PATHS)

complex:
	swiftlint lint --config .swiftlint.yml $(SWIFT_PATHS)

fmt format:
	xcrun swift-format format --in-place --recursive $(SWIFT_PATHS)

apm_ci:
	apm install --policy ./apm-policy.yml --frozen

apm_audit:
	apm audit --ci --policy ./apm-policy.yml
