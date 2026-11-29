"""Turn mobius CoreML packages into a FluidAudio v3 folder (for AsrModels.loadLocal).

    python build_model_dir.py <mobius_out_dir> <base_fluidaudio_dir> <dest_dir>

- Encoder.mlmodelc: 6-bit palette, one 64-entry LUT per tensor (k-means), as FluidInference's shipped encoder.
- Encoder_v2.mlmodelc: int8 linear symmetric per-channel, weight_threshold 2048 (mobius parakeet-ultra recipe).
- Decoder.mlmodelc, JointDecisionv3.mlmodelc: compiled as exported (fp16).
- Preprocessor.mlmodelc, parakeet_vocab.json: copied from the base folder (no learned weights / same tokenizer).
Run in the mobius environment (coremltools 9.0b1).
"""

import shutil
import subprocess
import sys
from pathlib import Path

import coremltools as ct
import coremltools.optimize.coreml as cto


def compile_to(pkg: Path | ct.models.MLModel, dest: Path, tmp: Path) -> None:
    if isinstance(pkg, ct.models.MLModel):
        pkg.save(str(tmp))
        pkg = tmp
    out = tmp.parent / "compiled"
    shutil.rmtree(out, ignore_errors=True)
    subprocess.run(
        ["xcrun", "coremlcompiler", "compile", str(pkg), str(out)],
        check=True,
        capture_output=True,
    )
    if dest.exists():
        shutil.rmtree(dest)
    shutil.move(str(out / (Path(pkg).stem + ".mlmodelc")), str(dest))
    print("wrote", dest)


def io(pkg: Path) -> str:
    spec = ct.models.MLModel(str(pkg), skip_model_load=True).get_spec()
    return f"{[i.name for i in spec.description.input]} -> {[o.name for o in spec.description.output]}"


def main(src: Path, base: Path, dest: Path) -> None:
    dest.mkdir(parents=True, exist_ok=True)
    work = dest.parent / f".{dest.name}-work"
    work.mkdir(exist_ok=True)
    enc = src / "parakeet_encoder.mlpackage"
    for name in (
        "parakeet_encoder",
        "parakeet_decoder",
        "parakeet_joint_decision_single_step",
    ):
        print(name, io(src / f"{name}.mlpackage"))

    fp16 = ct.models.MLModel(str(enc), skip_model_load=True)
    pal = cto.palettize_weights(
        fp16,
        cto.OptimizationConfig(
            global_config=cto.OpPalettizerConfig(
                mode="kmeans", nbits=6, granularity="per_tensor", weight_threshold=2048
            )
        ),
    )
    compile_to(pal, dest / "Encoder.mlmodelc", work / "enc6.mlpackage")
    q8 = cto.linear_quantize_weights(
        fp16,
        cto.OptimizationConfig(
            global_config=cto.OpLinearQuantizerConfig(
                mode="linear_symmetric",
                dtype="int8",
                granularity="per_channel",
                weight_threshold=2048,
            )
        ),
    )
    compile_to(q8, dest / "Encoder_v2.mlmodelc", work / "enc8.mlpackage")
    compile_to(
        src / "parakeet_decoder.mlpackage", dest / "Decoder.mlmodelc", work / "x"
    )
    compile_to(
        src / "parakeet_joint_decision_single_step.mlpackage",
        dest / "JointDecisionv3.mlmodelc",
        work / "x",
    )
    for f in ("Preprocessor.mlmodelc", "parakeet_vocab.json"):
        s, d = base / f, dest / f
        if d.exists():
            shutil.rmtree(d) if d.is_dir() else d.unlink()
        (shutil.copytree if s.is_dir() else shutil.copy)(s, d)
    shutil.rmtree(work)


if __name__ == "__main__":
    main(*map(Path, sys.argv[1:4]))
