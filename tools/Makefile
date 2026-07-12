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
	swift swift/star_detect/main.swift ../testdata/stack/img1.jpg ../output/star_detect.jpg --max-dimension 1536

sd_test_fast:
	swift -O swift/star_detect/main.swift ../testdata/stack/img1.jpg ../output/aaa_detect.jpg --output-json ../output/star_detect.json --max-dimension 1536

dg_test:
	swift swift/ss_composite_flow/detection_ground.swift ../testdata/aaa.jpg ../output/ground_mask.png

dg_test_fast:
	swift -O swift/ground_detect/main.swift ../testdata/stack/img1.jpg ../output/ground_mask.png --analysis-max-dimension 1500 --stars ../output/star_detect.json

ss_test_fast:
	swift -O swift/star_stack/main.swift ../testdata/stack ../output/composite.jpg --reference-image ../testdata/stack/img1.jpg --reference-stars ../output/star_detect.json --ground-mask ../output/ground_mask.png --stack-mode sigma-clip
