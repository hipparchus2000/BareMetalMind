"""Simulator backend: exact FP4xFP8 tile arithmetic (tiny_model.py),
the same arithmetic the Verilog Piranha cluster performs. No CPU/OS on
the board; this host program is the simulator twin. Hardware backend
(USB/serial to Tang) not yet proven -- honest stub."""
from .tiny_model import generate_exact, load_blob, VOCAB, IDX

class SimulatorBackend:
    name = "simulator-exact-tile-arithmetic"
    def __init__(self):
        self._blob = load_blob()
    def status(self):
        return {"hardware": False, "model": "baremetalmind-tiny",
                "weights_bytes": len(self._blob)}
    def generate_text(self, prompt, n=48):
        # Model vocab is lowercase a-z, space, . ? ' -- normalise input.
        p = "".join(c for c in prompt.lower() if c in IDX and c not in "\0\n")
        p = " ".join(p.split()) or "hello"
        return generate_exact(p, self._blob, max_tokens=min(n, 128))

class HardwareBackend:
    name = "hardware-stub"
    def status(self):
        return {"hardware": False}
    def generate_text(self, prompt, n=48):
        raise NotImplementedError(
            "hardware backend not proven yet; use simulator")
