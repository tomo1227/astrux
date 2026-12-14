# /// script
# requires-python = ">=3.12"
# dependencies = [
#     "coreai-models",
#     "transformers==5.9.0",
#     "tokenizers<0.23",
#     "huggingface-hub>=1.5,<2",
#     "torchvision",
# ]
#
# [tool.uv]
# override-dependencies = ["transformers==5.9.0", "huggingface-hub>=1.5,<2"]
#
# [tool.uv.sources]
# coreai-models = { git = "https://github.com/apple/coreai-models.git", rev = "505a54a4f578ad91c98be20f0570266178692d77", subdirectory = "python" }
# ///

import argparse
import json
import logging
import shutil
import tempfile
from pathlib import Path

from coreai_models.segmentation.pipeline import SegmentationExportConfig, export_segmentation
from transformers import AutoTokenizer


def write_sky_prompt(bundle: Path):
    tokenizer = AutoTokenizer.from_pretrained(bundle / "tokenizer", local_files_only=True)
    prompt = tokenizer("sky", padding="max_length", max_length=32, truncation=True)
    (bundle / "sky.json").write_text(
        json.dumps({"inputIDs": prompt["input_ids"], "attentionMask": prompt["attention_mask"]}) + "\n"
    )


def main():
    parser = argparse.ArgumentParser(description="Export a SAM 3 ground detection model.")
    parser.add_argument("--size", type=int, choices=(336, 672, 1008), default=1008)
    args = parser.parse_args()
    logging.basicConfig(level=logging.INFO)
    name = "SAM3GroundModels" if args.size == 336 else f"SAM3GroundModels{args.size}"
    destination = Path(__file__).resolve().parents[1] / "Astrux" / f"{name}.bundle"
    if destination.exists():
        raise FileExistsError(f"Move {destination} out of the project before exporting again.")

    with tempfile.TemporaryDirectory(prefix="astrux-sam3-") as staging:
        bundle = Path(
            export_segmentation(
                SegmentationExportConfig(output_dir=staging, output_name=destination.name, image_size=args.size)
            )
        )
        write_sky_prompt(bundle)
        shutil.move(str(bundle), str(destination))
    print(f"Saved SAM 3 ground detection model to {destination}")


if __name__ == "__main__":
    main()
