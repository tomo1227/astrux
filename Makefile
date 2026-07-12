.PHONY: help processing_sd_test processing_sd_clean

INPUT ?= testdata/stack/img1.jpg
OUTPUT_JPG ?= output/processing_detect.jpg
OUTPUT_JSON ?= output/processing_star_detect.json
MAX_DIMENSION ?= 1536

TMP_DETECT_SWIFT := /tmp/star_detect_processing_cli.swift
TMP_BIN := /tmp/run_processing_star_detect

help:
	@echo "Available targets:"
	@echo "  make processing_sd_test"
	@echo "  make processing_sd_clean"
	@echo "Variables (override as needed):"
	@echo "  INPUT=$(INPUT)"
	@echo "  OUTPUT_JPG=$(OUTPUT_JPG)"
	@echo "  OUTPUT_JSON=$(OUTPUT_JSON)"
	@echo "  MAX_DIMENSION=$(MAX_DIMENSION)"

processing_sd_test:
	sed 's/^import UIKit$$/import AppKit/' StarStacker/processing/star_detect.swift > $(TMP_DETECT_SWIFT)
	swiftc scripts/processing_star_detect_main.swift $(TMP_DETECT_SWIFT) -o $(TMP_BIN)
	$(TMP_BIN) $(INPUT) $(OUTPUT_JPG) $(OUTPUT_JSON) $(MAX_DIMENSION)

processing_sd_clean:
	rm -f $(TMP_DETECT_SWIFT) $(TMP_BIN)
