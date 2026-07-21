.PHONY: help processing_sd_test processing_dg_test

INPUT ?= testdata/stack/img1.jpg
OUTPUT_JPG ?= output/processing_detect.jpg
OUTPUT_JSON ?= output/processing_star_detect.json
MAX_DIMENSION ?= 1536
DG_INPUT ?= testdata/stack/img1.jpg
DG_OUTPUT ?= output/ground_mask.png
DG_STARS ?= output/processing_star_detect.json
DG_ANALYSIS_MAX_DIMENSION ?= 1536

TMP_DETECT_SWIFT := /tmp/star_detect_processing_cli.swift
TMP_BIN := /tmp/run_processing_star_detect
TMP_GROUND_SWIFT := /tmp/ground_detect_processing_cli.swift
TMP_GROUND_BIN := /tmp/run_processing_ground_detect

help:
	@echo "Available targets:"
	@echo "  make processing_sd_test"
	@echo "  make processing_dg_test"
	@echo "  make processing_sd_clean"
	@echo "Variables (override as needed):"
	@echo "  INPUT=$(INPUT)"
	@echo "  OUTPUT_JPG=$(OUTPUT_JPG)"
	@echo "  OUTPUT_JSON=$(OUTPUT_JSON)"
	@echo "  MAX_DIMENSION=$(MAX_DIMENSION)"
	@echo "  DG_INPUT=$(DG_INPUT)"
	@echo "  DG_OUTPUT=$(DG_OUTPUT)"
	@echo "  DG_STARS=$(DG_STARS)"
	@echo "  DG_ANALYSIS_MAX_DIMENSION=$(DG_ANALYSIS_MAX_DIMENSION)"

processing_sd_test:
	sed 's/^import UIKit$$/import AppKit/' StarStacker/processing/star_detect.swift > $(TMP_DETECT_SWIFT)
	swiftc scripts/processing_star_detect_main.swift $(TMP_DETECT_SWIFT) -o $(TMP_BIN)
	$(TMP_BIN) $(INPUT) $(OUTPUT_JPG) $(OUTPUT_JSON) $(MAX_DIMENSION)

processing_dg_test:
	sed 's/^import UIKit$$/import AppKit/' StarStacker/processing/ground_detect.swift > $(TMP_GROUND_SWIFT)
	swiftc scripts/processing_ground_detect_main.swift $(TMP_GROUND_SWIFT) -o $(TMP_GROUND_BIN)
	$(TMP_GROUND_BIN) $(DG_INPUT) $(DG_OUTPUT) --analysis-max-dimension $(DG_ANALYSIS_MAX_DIMENSION) --stars $(DG_STARS)
