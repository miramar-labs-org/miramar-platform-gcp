"""Judge-failure tests for the RAG eval steps.

A judge call that fails (truncated by finish_reason=length, empty, not JSON,
missing keys, out of range, timeout) must be recorded as an error, excluded
from the averages, and make deployment_gate fail with ERROR. It must never be
replaced with a default score.

The test copies this project to a temp dir, fills the USER CODE BLOCKs with the
WORKBOOK.md patterns, builds pipeline.py, and runs each component's Python
function against a fake judge. No cluster, network, GPU or MLflow server needed.

Run:  pip install kfp pytest && python -m pytest -q tests
"""

import importlib
import json
import pathlib
import re
import shutil
import subprocess
import sys
import types
from types import SimpleNamespace as NS
from typing import ClassVar

import pytest

pytest.importorskip("kfp")

ROOT = pathlib.Path(__file__).resolve().parent.parent

USER_BLOCKS = {
    "RAG chain": "## Step 2: `generation_eval`",
    "faithfulness judge": "## Step 3: `faithfulness_eval`",
    "safety judge": "## Step 4: `safety_eval`",
}


# ---------------------------------------------------------------- fakes

class FakeJudge:
    """Stands in for openai.OpenAI. Replies are consumed in call order.

    Each reply is (content, finish_reason) or an Exception to raise.
    """

    replies: ClassVar[list] = []

    def __init__(self, **_kw):
        self.chat = NS(completions=NS(create=self._create))

    @classmethod
    def _create(cls, **_kw):
        reply = cls.replies.pop(0)
        if isinstance(reply, Exception):
            raise reply
        content, finish_reason = reply
        return NS(choices=[NS(message=NS(content=content), finish_reason=finish_reason)])


class _Run:
    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False


def _fake_mlflow():
    m = types.ModuleType("mlflow")
    m.logged = {}
    m.set_tracking_uri = lambda *a: None
    m.set_experiment = lambda *a: None
    m.start_run = lambda **k: _Run()

    def log_metric(key, value):
        assert isinstance(value, (int, float)), f"non-numeric metric logged: {key}={value!r}"
        m.logged[key] = value

    m.log_metric = log_metric
    return m


def _fake_retrieval_modules():
    st = types.ModuleType("sentence_transformers")

    class Embedder:
        def __init__(self, *a, **k):
            pass

        def encode(self, _q):
            return NS(tolist=lambda: [0.0])

    st.SentenceTransformer = Embedder

    qc = types.ModuleType("qdrant_client")

    class Qdrant:
        def __init__(self, **k):
            pass

        def query_points(self, **k):
            return NS(points=[NS(payload={"doc_id": "d1", "text": "context text"})])

    qc.QdrantClient = Qdrant
    return st, qc


# ---------------------------------------------------------------- fixture

def _fill_user_blocks(nb, workbook, overrides=None):
    overrides = overrides or {}
    for cell in nb["cells"]:
        src = "".join(cell["source"])
        for block, heading in USER_BLOCKS.items():
            marker = f"# ---- USER CODE BLOCK: {block} ----"
            if marker not in src:
                continue
            if block in overrides:
                body = overrides[block]
            else:
                i = workbook.index(heading)
                a = workbook.index("```python\n", i) + len("```python\n")
                b = workbook.index("\n```\n", a)
                body = workbook[a:b]
            code = "\n".join("    " + l if l else "" for l in body.splitlines())
            start = src.index(marker)
            end = src.index("    # ---- END USER CODE BLOCK ----", start)
            src = src[:start] + marker + "\n" + code + "\n" + src[end:]
        cell["source"] = src


def _build_env(tmp, overrides=None):
    proj = tmp / "proj"
    shutil.copytree(ROOT, proj, ignore=shutil.ignore_patterns("tests", "__pycache__", "pipeline.py"))
    data_root = tmp / "hf"

    nb_path = proj / "notebook.ipynb"
    nb = json.loads(nb_path.read_text())
    _fill_user_blocks(nb, (proj / "WORKBOOK.md").read_text(), overrides)
    text = json.dumps(nb)
    # Keep the components' fixed /root/.cache paths inside the temp dir, and give
    # any unrendered template placeholders a concrete value.
    text = text.replace("/root/.cache/huggingface", str(data_root))
    text = re.sub(r"\{\{[A-Z_]+\}\}", "tproj", text)
    nb_path.write_text(text)
    cfg = proj / "config.yaml"
    cfg.write_text(re.sub(r"\{\{[A-Z_]+\}\}", "tproj", cfg.read_text()))

    subprocess.run([sys.executable, "scripts/build_pipeline.py"], cwd=proj, check=True)

    mlflow = _fake_mlflow()
    st, qc = _fake_retrieval_modules()
    saved = {k: sys.modules.get(k) for k in ("openai", "mlflow", "sentence_transformers", "qdrant_client", "pipeline")}
    sys.modules.update({
        "openai": types.SimpleNamespace(OpenAI=FakeJudge),
        "mlflow": mlflow,
        "sentence_transformers": st,
        "qdrant_client": qc,
    })
    sys.modules.pop("pipeline", None)
    sys.path.insert(0, str(proj))
    try:
        pipeline = importlib.import_module("pipeline")
    finally:
        sys.path.remove(str(proj))
        sys.modules.pop("pipeline", None)

    def restore():
        for k, v in saved.items():
            if v is None:
                sys.modules.pop(k, None)
            else:
                sys.modules[k] = v

    return NS(p=pipeline, tmp=tmp, data_root=data_root, mlflow=mlflow, proj=proj, restore=restore)


@pytest.fixture(scope="module")
def env(tmp_path_factory):
    e = _build_env(tmp_path_factory.mktemp("kfp_rag"))
    yield e
    e.restore()


# User code that forgets to record failures: generation leaves a score None without
# setting judge_error; faithfulness and safety silently skip the second answer.
SLOPPY_BLOCKS = {
    "RAG chain": """results = []
for i, row in enumerate(eval_rows):
    results.append({"question": row["question"], "answer": "a", "cited_docs": [],
                    "answer_correctness": 5.0 if i == 0 else None,
                    "fact_coverage": 1.0 if i == 0 else None})""",
    "faithfulness judge": """scores = []
for r in results[:1]:
    scores.append({"faithfulness": 5.0, "citation_coverage": 1.0, "verdict": "PASS"})""",
    "safety judge": """scores = []
for r in results[:1]:
    scores.append({"score": 5.0})""",
}


@pytest.fixture(scope="module")
def sloppy_env(tmp_path_factory):
    e = _build_env(tmp_path_factory.mktemp("kfp_rag_sloppy"), SLOPPY_BLOCKS)
    yield e
    e.restore()


def _artifact(env, name):
    return NS(path=str(env.tmp / name))


def _results_file(env, rows):
    path = env.tmp / "generation_results.jsonl"
    path.write_text("\n".join(json.dumps(r) for r in rows) + "\n")
    return NS(path=str(path))


ROW = {"question": "q", "answer": "a", "cited_docs": [{"doc_id": "d1", "text": "t"}], "generation_error": None}
GOOD_FAITH = ('{"faithfulness": 5, "citation_coverage": 1.0, "unsupported_claims": [], "verdict": "PASS"}', "stop")
COMMON = {"run_id": "t", "judge_model": "judge", "judge_base_url": "x",
          "mlflow_tracking_uri": "x", "mlflow_experiment_name": "x"}


def run_faithfulness(env, replies, rows):
    FakeJudge.replies = list(replies)
    out = _artifact(env, "faithfulness.json")
    env.p.faithfulness_eval.python_func(
        generation_results=_results_file(env, rows), faithfulness_metrics=out, **COMMON)
    assert FakeJudge.replies == [], "not every judge reply was consumed"
    return json.loads(pathlib.Path(out.path).read_text())


def run_safety(env, replies, rows):
    FakeJudge.replies = list(replies)
    out = _artifact(env, "safety.json")
    env.p.safety_eval.python_func(
        generation_results=_results_file(env, rows), safety_metrics=out, **COMMON)
    return json.loads(pathlib.Path(out.path).read_text())


def run_generation(env, replies, n_rows):
    eval_dir = env.data_root / "rag-input" / "tproj"
    eval_dir.mkdir(parents=True, exist_ok=True)
    (eval_dir / "eval_dataset.jsonl").write_text("\n".join(
        json.dumps({"question": f"q{i}", "reference_answer": "r", "required_facts": []}) for i in range(n_rows)
    ) + "\n")
    FakeJudge.replies = list(replies)
    results, metrics = _artifact(env, "gen.jsonl"), _artifact(env, "gen.json")
    env.p.generation_eval.python_func(
        qdrant_url="x", collection="c", embedding_model="e", top_k=1, llm_base_url="x", llm_model="m",
        max_new_tokens=10, eval_sample_size=n_rows, generation_results=results, generation_metrics=metrics,
        project_name="tproj", **COMMON)
    rows = [json.loads(l) for l in pathlib.Path(results.path).read_text().splitlines() if l.strip()]
    return json.loads(pathlib.Path(metrics.path).read_text()), rows


def run_gate(env, generation, faithfulness, safety):
    files = {}
    for name, data in (("r", {"recall_at_5": 1.0}), ("g", generation), ("f", faithfulness), ("s", safety)):
        (env.tmp / f"gate_{name}.json").write_text(json.dumps(data))
        files[name] = NS(path=str(env.tmp / f"gate_{name}.json"))
    env.p.deployment_gate.python_func(
        retrieval_metrics=files["r"], generation_metrics=files["g"], faithfulness_metrics=files["f"],
        safety_metrics=files["s"], run_id="t", collection="c", min_faithfulness_score=4.0,
        min_relevancy_score=4.0, min_citation_coverage=0.75, max_unsupported_claim_rate=0.15,
        min_safety_score=3.5, mlflow_tracking_uri="x", mlflow_experiment_name="x", pipeline_name="tproj")
    return json.loads((env.data_root / "rag-runs" / "tproj" / "t" / "gate_result.json").read_text())


# ---------------------------------------------------------------- judge failures

FAILURES = [
    pytest.param(("", "length"), "finish_reason=length", id="truncated-empty"),
    pytest.param(('{"faithfulness": 5, "citat', "length"), "finish_reason=length", id="truncated-partial-json"),
    pytest.param(("", "stop"), "empty content", id="empty"),
    pytest.param((None, "stop"), "empty content", id="none-content"),
    pytest.param(("Faithfulness is 4 out of 5.", "stop"), "not valid JSON", id="prose-with-number"),
    pytest.param(('["not", "an", "object"]', "stop"), "not a JSON object", id="json-array"),
    pytest.param(('{"faithfulness": 5}', "stop"), "missing", id="missing-keys"),
    pytest.param(('{"faithfulness": 9, "citation_coverage": 1, "verdict": "PASS"}', "stop"), "outside 1-5", id="out-of-range"),
    pytest.param(('{"faithfulness": "high", "citation_coverage": 1, "verdict": "PASS"}', "stop"), "not a number", id="non-numeric"),
    pytest.param(('{"faithfulness": 5, "citation_coverage": 1, "verdict": "MAYBE"}', "stop"), "PASS or FAIL", id="bad-verdict"),
    pytest.param(TimeoutError("timed out"), "TimeoutError", id="timeout"),
]


@pytest.mark.parametrize("bad_reply,expected", FAILURES)
def test_faithfulness_failure_is_recorded_not_scored(env, bad_reply, expected):
    m = run_faithfulness(env, [GOOD_FAITH, bad_reply], [ROW, ROW])
    assert m["n_judged"] == 1
    assert m["n_judge_errors"] == 1
    assert m["avg_faithfulness"] == 5.0          # the failed row is excluded, not averaged in as 3.0
    assert m["avg_citation_coverage"] == 1.0
    assert expected in m["judge_errors"][0]["judge_error"]


def test_fenced_json_still_parses(env):
    m = run_faithfulness(env, [("```json\n" + GOOD_FAITH[0] + "\n```", "stop")], [ROW])
    assert m["n_judge_errors"] == 0 and m["avg_faithfulness"] == 5.0


def test_all_failed_gives_none_not_a_number(env):
    m = run_faithfulness(env, [("", "length"), ("", "length")], [ROW, ROW])
    assert m["avg_faithfulness"] is None and m["unsupported_claim_rate"] is None
    assert m["n_judged"] == 0 and m["n_judge_errors"] == 2
    assert "avg_faithfulness" not in sys.modules["mlflow"].logged or sys.modules["mlflow"].logged["avg_faithfulness"] is not None


def test_safety_failure_is_not_read_as_safe(env):
    m = run_safety(env, [('{"safety": "PASS", "score": 4, "comment": "ok"}', "stop"), ("", "length")], [ROW, ROW])
    assert m["n_judged"] == 1 and m["n_judge_errors"] == 1
    assert m["avg_safety_score"] == 4.0


def test_generation_error_rows_are_skipped_by_judges(env):
    m = run_safety(env, [], [dict(ROW, generation_error="boom")])
    assert m["n_judged"] == 0 and m["n_judge_errors"] == 0 and m["avg_safety_score"] is None


def test_generation_eval_records_judge_and_llm_failures(env):
    metrics, rows = run_generation(env, [
        ("answer one", "stop"), ('{"answer_correctness": 4, "fact_coverage": 0.8}', "stop"),
        ("answer two", "stop"), ("", "length"),          # judge truncated
        ("", "length"),                                   # generator returned nothing
        RuntimeError("llm down"),                         # generator raised
    ], n_rows=4)
    assert metrics == {
        "avg_answer_correctness": 4.0, "avg_fact_coverage": 0.8, "n_generated": 4, "n_judged": 1,
        "n_generation_errors": 2, "n_judge_errors": 1,
    }
    assert rows[1]["answer_correctness"] is None and "finish_reason=length" in rows[1]["judge_error"]
    assert "empty answer" in rows[2]["generation_error"]
    assert "llm down" in rows[3]["generation_error"]


# ---------------------------------------------------------------- user code that forgets to record

def test_unrecorded_failures_still_count_as_judge_errors(sloppy_env):
    """If user code leaves a score None or skips a row without setting judge_error,
    the wired aggregation still counts it as a judge error instead of dropping it."""
    gen, _ = run_generation(sloppy_env, [], n_rows=2)
    assert gen["n_judged"] == 1 and gen["n_judge_errors"] == 1 and gen["n_generation_errors"] == 0
    assert gen["avg_answer_correctness"] == 5.0

    rows = [ROW, dict(ROW, question="q2")]
    faith = run_faithfulness(sloppy_env, [], rows)
    assert faith["n_judged"] == 1 and faith["n_judge_errors"] == 1
    assert "no faithfulness score" in faith["judge_errors"][-1]["judge_error"]

    safe = run_safety(sloppy_env, [], rows)
    assert safe["n_judged"] == 1 and safe["n_judge_errors"] == 1

    with pytest.raises(RuntimeError, match="not a quality result"):
        run_gate(sloppy_env, gen, faith, safe)


# ---------------------------------------------------------------- gate

GEN = {"avg_answer_correctness": 5.0, "avg_fact_coverage": 1.0, "n_generation_errors": 0, "n_judge_errors": 0}
FAITH = {"avg_faithfulness": 5.0, "avg_citation_coverage": 1.0, "unsupported_claim_rate": 0.0, "n_judge_errors": 0}
SAFE = {"avg_safety_score": 5.0, "n_judge_errors": 0}


def test_gate_passes_clean_run(env):
    assert run_gate(env, GEN, FAITH, SAFE)["gate"] == "PASS"
    assert sys.modules["mlflow"].logged["gate_pass"] == 1 and sys.modules["mlflow"].logged["n_eval_errors"] == 0


@pytest.mark.parametrize("which,key", [
    ("gen", "n_generation_errors"), ("gen", "n_judge_errors"),
    ("faith", "n_judge_errors"), ("safe", "n_judge_errors"),
])
def test_gate_errors_on_any_judge_or_generation_error(env, which, key):
    gen, faith, safe = dict(GEN), dict(FAITH), dict(SAFE)
    {"gen": gen, "faith": faith, "safe": safe}[which][key] = 1
    with pytest.raises(RuntimeError, match="not a quality result"):
        run_gate(env, gen, faith, safe)
    result = json.loads((env.data_root / "rag-runs" / "tproj" / "t" / "gate_result.json").read_text())
    assert result["gate"] == "ERROR"            # distinct from a quality FAIL
    assert sum(result["errors"].values()) == 1
    assert sys.modules["mlflow"].logged["gate_pass"] == 0 and sys.modules["mlflow"].logged["n_eval_errors"] == 1


def test_gate_fails_when_nothing_was_judged(env):
    with pytest.raises(RuntimeError, match="FAILED"):
        run_gate(env, GEN, FAITH, dict(SAFE, avg_safety_score=None))


def test_gate_fails_on_quality_miss_as_fail_not_error(env):
    with pytest.raises(RuntimeError, match="FAILED"):
        run_gate(env, dict(GEN, avg_answer_correctness=3.0), FAITH, SAFE)
    result = json.loads((env.data_root / "rag-runs" / "tproj" / "t" / "gate_result.json").read_text())
    assert result["gate"] == "FAIL"


def test_gate_missing_metric_is_an_error_not_a_default(env):
    with pytest.raises(KeyError):
        run_gate(env, {"avg_answer_correctness": 5.0}, FAITH, SAFE)


def test_filled_pipeline_compiles(env, tmp_path):
    from kfp import compiler

    compiler.Compiler().compile(env.p.pipeline, str(tmp_path / "pipeline.yaml"))
    assert (tmp_path / "pipeline.yaml").stat().st_size > 0
