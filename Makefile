SCRIPT := scripts/star_detect.swift
MAX_DIM ?= 1536
INPUT ?= testdata/DSC01521.jpg
OUTPUT ?= testdata/output/$(notdir $(basename $(INPUT))).jpg
OUTDIR ?= testdata/output

.PHONY: help detect detect-all clean-output

help:
	@echo "Usage:"
	@echo "  make detect INPUT=testdata/DSC01521.jpg OUTPUT=testdata/output/DSC01521.jpg MAX_DIM=1536"
	@echo "  make detect-all MAX_DIM=1536"
	@echo ""
	@echo "Variables:"
	@echo "  INPUT   : single input image path (default: $(INPUT))"
	@echo "  OUTPUT  : single output image path (default: $(OUTPUT))"
	@echo "  MAX_DIM : detection max dimension (default: $(MAX_DIM))"
	@echo "  OUTDIR  : output directory for detect-all (default: $(OUTDIR))"

detect:
	@mkdir -p "$(dir $(OUTPUT))"
	./$(SCRIPT) "$(INPUT)" "$(OUTPUT)" "$(MAX_DIM)"

detect-all:
	@mkdir -p "$(OUTDIR)"
	@set -e; \
	for f in testdata/*.jpg; do \
		[ -e "$$f" ] || continue; \
		base=$$(basename "$$f" .jpg); \
		out="$(OUTDIR)/$${base}.jpg"; \
		echo "[detect] $$f -> $$out"; \
		./$(SCRIPT) "$$f" "$$out" "$(MAX_DIM)"; \
	done

clean-output:
	rm -f "$(OUTDIR)"/*.jpg
