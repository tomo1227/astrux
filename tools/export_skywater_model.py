import argparse
from pathlib import Path

import coremltools as ct
import numpy as np
import segmentation_models_pytorch as smp
import torch
from huggingface_hub import hf_hub_download
from safetensors.torch import load_file


def main():
    parser = argparse.ArgumentParser(description="Export SkyWater-Seg for StarStacker.")
    parser.add_argument("--core-ml-only", action="store_true")
    parser.add_argument("--checkpoint", type=Path)
    args = parser.parse_args()

    checkpoint = args.checkpoint or hf_hub_download(
        repo_id="Realcat/skywater_seg",
        filename="model.safetensors",
        revision="dac255883ec5faf508561a47172096bfd8708db0",
    )
    model = smp.Segformer(encoder_name="mit_b2", encoder_weights=None, classes=4).eval()
    weights = load_file(checkpoint)
    model.load_state_dict({name.removeprefix("_model."): value for name, value in weights.items()})
    sample = torch.zeros(1, 3, 384, 384)
    destination = Path(__file__).resolve().parents[1] / "StarStacker"

    with torch.no_grad():
        traced = torch.jit.trace(model, sample)
    converted = ct.convert(
        traced,
        inputs=[ct.TensorType(name="image", shape=sample.shape, dtype=np.float32)],
        outputs=[ct.TensorType(name="logits", dtype=np.float32)],
        minimum_deployment_target=ct.target.iOS18,
    )
    converted.save(destination / "SkyWaterSeg.mlpackage")

    if not args.core_ml_only:
        from coreai_torch import TorchConverter, get_decomp_table

        with torch.no_grad():
            exported = torch.export.export(model, (sample,)).run_decompositions(get_decomp_table())
        program = TorchConverter().add_exported_program(
            exported, input_names=["image"], output_names=["logits"]
        ).to_coreai()
        bundle = destination / "SkyWaterModels.bundle"
        bundle.mkdir(exist_ok=True)
        # Keep the 27+ model opaque to Xcode's compiler so the app can still target 26.5.
        program.save_asset(bundle / "SkyWaterSeg.aimodel")


if __name__ == "__main__":
    main()
