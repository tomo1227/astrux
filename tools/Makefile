.PHONY: help detection_ground_swift ss_composite_test_swift ss_composite_test_swift_dry_run

SCRIPT := swift/ss_composite_flow/run_ss_composite.swift
GROUND_SCRIPT := swift/ss_composite_flow/detection_ground.swift

help:
	@echo "Available targets:"
	@echo "  make -C tools detection_ground_swift INPUT=<img> OUTPUT=<mask.png>"
	@echo "  make -C tools ss_composite_test_swift"
	@echo "  make -C tools ss_composite_test_swift_dry_run"

detection_ground_swift:
	@if [ -z "$(INPUT)" ] || [ -z "$(OUTPUT)" ]; then \
		echo "Usage: make -C tools detection_ground_swift INPUT=<img> OUTPUT=<mask.png> [EXTRA=\"--extra-input ...\"]"; \
		exit 1; \
	fi
	./$(GROUND_SCRIPT) $(INPUT) $(OUTPUT) $(EXTRA)

ss_composite_test_swift:
	./$(SCRIPT)

ss_composite_test_swift_dry_run:
	./$(SCRIPT) --dry-run
