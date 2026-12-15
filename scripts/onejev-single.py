"""Use one llama.cpp request when there is no shared prefix to reuse across questions."""
from qev import cli, llamacpp
class SinglePass(llamacpp.LlamaCppEngine):
    def _run_sequential(self, state, rendered):
        self.single_question = len(rendered) == 1
        return super()._run_sequential(state, rendered)
    def _prefill(self, prefix):
        if getattr(self, "single_question", False):
            return {}
        return super()._prefill(prefix)
llamacpp.LlamaCppEngine = SinglePass
cli.main()
