.PHONY: help dg_test dg_test_fast ss_composite_test_swift ss_composite_test_swift_dry_run sd_test sd_test_fast

help:
	@echo "Available targets:"
	@echo "  make -C tools dg_test"
	@echo "  make -C tools dg_test_fast"
	@echo "  make -C tools sd_test"
	@echo "  make -C tools sd_test_fast"
	@echo "  make -C tools ss_composite_test_swift"
	@echo "  make -C tools ss_composite_test_swift_dry_run"

sd_test:
	swift swift/star_detect/main.swift ../testdata/img1.jpg ../output/aaa_detect.jpg --max-dimension 1536

sd_test_fast:
	swift -O swift/star_detect/main.swift ../testdata/img1.jpg ../output/aaa_detect.jpg --max-dimension 1536

dg_test:
	swift swift/ss_composite_flow/detection_ground.swift ../testdata/aaa.jpg ../output/aaa_ground_mask.png $(EXTRA)

dg_test_fast:
	swift -O swift/ss_composite_flow/detection_ground.swift ../testdata/aaa.jpg ../output/aaa_ground_mask.png $(EXTRA)

ss_composite_test_swift:
	swift swift/ss_composite_flow/run_ss_composite.swift

ss_composite_test_swift_dry_run:
	swift swift/ss_composite_flow/run_ss_composite.swift --dry-run
