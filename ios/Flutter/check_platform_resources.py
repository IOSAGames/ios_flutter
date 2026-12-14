"""Check the Runner.app resources after Flutter has embedded its frameworks."""

import sys
from pathlib import Path


def main():
    bundle = Path(sys.argv[1])
    if not bundle.is_dir():
        sys.exit(f"error: Runner app bundle is missing: {bundle}")

    # Xcode can flatten individual resource files into the app root. Compare
    # them with the actual module sources so unrelated resources remain valid.
    project = Path(__file__).resolve().parents[2]
    modules = {"platform_app", "platform_hot"}
    sources = {}
    for module in modules:
        for source in (project / module).rglob("*.dart"):
            sources.setdefault(source.name, []).append(source)

    for resource in bundle.rglob("*"):
        if resource.suffix in {".evc", ".qjs"} or (
            resource.name in modules | {"platform"} and resource.parent.name in {bundle.name, "flutter_assets"}
        ):
            sys.exit(f"error: Runner contains a platform module resource: {resource}")
        if resource.name in sources and resource.is_file():
            content = resource.read_bytes()
            if any(source.read_bytes() == content for source in sources[resource.name]):
                sys.exit(f"error: Runner contains a platform module source: {resource}")


if __name__ == "__main__":
    main()
