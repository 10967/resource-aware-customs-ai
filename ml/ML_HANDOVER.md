# ML handover | Customs Risk Analysis

**Owner: Radwa, Machine Learning.** Malak integrates Python predictions, Oumaima
packages and measures the runtime, and Fatiha designs infrastructure benchmarks.
This release contains no server, HTTP routes, containers or load generators. Candidates
are research releases for supervised review. No automated enforcement is validated.

## Artifact map

This guide covers the six Git LFS profiles on branch `radwa-ml-deliverables`.
Paths are relative to `ml/`. The [manifest](deployment_manifest.json) lists every
published path under `github.files`. Each profile and file has an availability flag.
A_lr, A_bal, A_xgb and C3 (PyTorch) remain local only. Use C3_onnx for ONNX FP32.
Only load trusted joblib files. Validate the commit independently before inference.
The loader verifies SHA-256 hashes for each profile before deserialization.

|Profile|Relative artifact|Purpose|
|---|---|---|
|A|artifacts/fraud/forest.joblib|Candidate, standard Random Forest|
|B|artifacts/valuation/isolation_forest.joblib|Candidate, global Isolation Forest|
|C1|artifacts/commodity/C1.joblib|Candidate, calibrated TF-IDF logistic regression|
|C2|artifacts/commodity/C2.joblib|Low-latency calibrated MLP|
|C3_onnx|artifacts/commodity/distilbert/cpu_v1/distilbert_fp32.onnx|FP32 parity reference|
|C4|artifacts/commodity/distilbert/cpu_v1/distilbert_int8.onnx|Dynamic INT8 option|

Both ONNX profiles also require `config.json`, `labels.json`,
`tokenizer.json` and `decision.json` under `artifacts/commodity/distilbert/selected/`.
The tokenizer is loaded directly with tokenizers. C1 and C2 contain their own fitted
vectorizer, estimator, ordered string labels and calibration. A and B contain fitted
preprocessing. No training data, notebooks, Colab archives or environment directories
are required for serving. The B alternatives are archived measurements and configurations
only. The original benchmark persisted only global05. No missing models were reconstructed.

## Malak | Integration contract

Run in PowerShell from the clone root with Git LFS and Python 3.12 x64.
Use a new environment outside the checkout.

~~~powershell
git lfs install --local
git lfs pull origin
git lfs fsck
py -3.12 -m venv ..\ml-runtime
$python = (Resolve-Path ..\ml-runtime\Scripts\python.exe).Path
Set-Location ml
& $python -m pip install -r requirements-ml.txt -r requirements-ml-onnx.txt
& $python -m pip check
& $python smoke_ml.py A B C1 C2 C3_onnx C4
~~~

For backend integration add the absolute path of this checkout's ml directory
to PYTHONPATH and install the same requirements in the backend interpreter.
Keep the directory tree intact. Start with A, B and C1 and load optional profiles
only when needed. Avoid loading all models in every worker by default.

Load once at process startup and reuse the objects. The smoke script uses real
fixture rows and is not a prediction benchmark.

~~~python
from customs_ml.inference import load_model, score_fraud, score_valuation, classify_hs4
from smoke_ml import DECLARATION, DESCRIPTION

fraud = load_model("A")
valuation = load_model("B")
classifier = load_model("C1")
print(score_fraud(fraud, DECLARATION))
print(score_valuation(valuation, DECLARATION))
print(classify_hs4(classifier, DESCRIPTION, "040610", top_k=5))
~~~

The two tabular calls share a synthetic declaration. The text comes from a separate
CBP training row. There is no join key between these sources. Do not attach a generated
description to a declaration that lacks one. Use the example for wiring only.

### A | score_fraud(package, payload) -> dict

The following payload is from declaration 34131149. Field names and case matter.

~~~python
payload = {
    "Date": "2020-01-01", "Office ID": 20, "Import Type": 11, "Import Use": 21,
    "Payment Type": 11, "Mode of Transport": 10, "HS6 Code": "071080",
    "Country of Departure": "VN", "Country of Origin": "VN", "Tax Rate": 27.0,
    "Tax Type": "A", "Country of Origin Indicator": "B",
    "Net Mass": 24000.0, "Item Price": 6364800.0
}
~~~

|Keys|Required type and meaning|
|---|---|
|Date|Valid calendar date string YYYY-MM-DD. Adapter derives year, month and day.|
|Office ID, Import Type, Import Use, Payment Type, Mode of Transport|Integers, categorical codes, not booleans|
|HS6 Code|Six ASCII digits as text. Keep leading zeros. Only A converts to integer internally.|
|Country of Departure, Country of Origin|Nonempty country code strings in the training convention|
|Tax Type, Country of Origin Indicator|Nonempty category strings|
|Tax Rate|Finite number in percentage points, as stored in the data|
|Net Mass, Item Price|Finite numbers in kg and KRW respectively|

All 14 keys are required by the adapter. Reject missing, null, invalid or non-finite
values before scoring. It raises ValueError on invalid fields and ignores extras.
Unknown well-typed categories use the trained encoder's ignore behavior. Input shape
validation does not verify tariff legality or realistic ranges. Do not pass Fraud
or Critical Fraud. For the low-level `customs_ml.fraud.predict(package, dataframe)`,
use the original numeric HS6 dtype. It returns score and decision arrays.

The adapter returns `score` (float for class 1, not calibrated), `decision` (integer
0 or 1), and `threshold` (float). Decision 1 means score >= threshold and suggests
review. The A threshold is 0.25. Do not substitute
the estimator's default decision. The fixture gives A score about 0.01333 and decision 0.

### B | score_valuation(model, payload) -> dict

Use the same payload or just Item Price (KRW), Net Mass (kg) and HS6 Code (string).
Use finite positive numeric amounts. Missing, nonnumeric, nonpositive or infinite
amounts return `status="invalid_price_or_mass"` with null score and decision.
Do not convert null to a normal declaration. Missing or malformed HS codes fall
back to global statistics. The legacy normalizer zero-pads shorter numeric codes;
send all six digits to avoid ambiguity.

|Output|Meaning|
|---|---|
|status, model_version|scored or invalid_price_or_mass, and valuation-1.0|
|anomaly_score|Negative score_samples. Higher is more unusual, not a probability.|
|threshold, is_anomaly|Flag strictly above 0.5536591301977322. Equality is not flagged.|
|reference, route|HS6, HS4, HS2 or global reference. Selected model route is global.|
|valuation_direction|low below robust z = -2, high above +2, otherwise undetermined. Always undetermined without an HS reference.|

The fixture gives score about 0.42240, global reference and false. Evaluate direction
and anomaly separately. The 5% contamination assumption defines an experimental workload.
It does not establish undervaluation or fraud. Raw batch entry point:
`customs_ml.valuation.predict(model, dataframe)`.

### C | classify_hs4(package, description, declared_hs, top_k=5) -> dict

Pass a nonempty English string, a digit string of length 4, 6, 8 or 10 and a positive
integer k (use 1–197). Preserve leading zeros and remove tariff punctuation upstream.
Malformed inputs raise ValueError. If text or the declaration is missing, leave C
unscored. Only the description enters the classifier. The declared code is used for
scope checking and comparison at four digits.

~~~python
# Existing CBP training example, row 1177
result = classify_hs4(classifier, "Mozzarella cheese made from water buffalo milk.", "040610")
~~~

|Output|Meaning|
|---|---|
|model_version, classification_level|Pipeline identifier and HS4|
|declared_hs_code, predicted_hs_code|Original string and most likely four-digit suggestion|
|top_k_predictions|Descending list of objects with hs4 and confidence|
|confidence|Calibrated top score, a float. Do not apply temperature twice.|
|abstained|True for unsupported declared heading, insufficient confidence or insufficient margin|
|is_mismatch|Null on abstention, otherwise whether the predicted HS4 differs from the declared prefix|

|Profile|Temperature|Minimum confidence|Minimum top-two gap|
|---|---:|---:|---:|
|C1|0.5979714061|0.84|0.30|
|C2|1.5645492011|0.78|0.30|
|C3_onnx, C4|0.8148891775|0.90|0.30|

Use the stored full-precision values. On abstention, do not treat the candidate code
as accepted. A confident mismatch suggests review. A matching heading says nothing
about finer subheading correctness. The example returns 0406 with C1. C4 also ranked
0406 first, but abstained in the single-record check. This is an expected outcome.

### ONNX INT8 example

~~~python
from customs_ml.inference import load_model, classify_hs4
int8 = load_model("C4")
print(classify_hs4(int8, "Mozzarella cheese made from water buffalo milk.", "040610"))
~~~

This path uses ONNX Runtime CPU without torch, transformers, network or conversion.
It uses the saved tokenizer with special tokens and a 128-token limit, pads to
multiples of eight, supplies int64 input_ids and attention_mask and maps 197 logits
in the frozen label order. Never substitute a new tokenizer. Quantization is dynamic;
batch composition can change the result. Validate equivalence for any new batching policy.

## Oumaima | Runtime bill of materials

Base interpreter tested on Windows 11 x64 with Python 3.12.7. Keep joblib/sklearn
versions aligned. The requirements are direct pins; the archived lock and CPU
environment files record the tested environment, not a portable OS image.
Recheck wheel availability, CPU instruction support, output parity and memory
on any different OS or CPU. No CUDA device is needed for these profiles.

|Requirements file|Profiles and additions|
|---|---|
|requirements-ml-core.txt|B, C1, C2. NumPy 2.5.5, pandas 2.2.3, SciPy 1.18.1, sklearn 1.6.1, joblib 1.6.0, threadpoolctl 3.8.0|
|requirements-ml.txt|Core plus psutil 7.2.2 and XGBoost 3.5.0 imported by fraud.py even for the standard forest. Covers A, B, C1 and C2.|
|requirements-ml-onnx.txt|Core plus onnxruntime 1.23.2 and tokenizers 0.21.4. C3_onnx and C4.|

Set the following before interpreter startup for the single-thread reference.

~~~powershell
$env:OMP_NUM_THREADS="1"
$env:MKL_NUM_THREADS="1"
$env:OPENBLAS_NUM_THREADS="1"
$env:BLIS_NUM_THREADS="1"
$env:TOKENIZERS_PARALLELISM="false"
$env:HF_HUB_OFFLINE="1"
~~~

|Profile|Deployment MiB|Inference peak RSS MiB|Source and scope|
|---|---:|---:|---|
|A|229.74|388.18|Separate handover replay, 100 timed calls. Original training peak 419.78.|
|B|0.99|184.95|Warm process after fit. Original training peak 191.28.|
|C1|23.60|199.52|Median of three isolated peaks|
|C2|59.98|213.48|Median of three isolated peaks|
|C3_onnx|256.79|458.18|Median of three isolated peaks|
|C4|133.47|334.25|Median of three isolated peaks|

MiB uses 1,048,576 bytes. Sizes count the stored model and required model sidecars,
excluding interpreter, libraries and source files. RSS is process memory sampled
during prediction, including imported libraries and resident inputs. Startup spikes
and concurrent requests are outside this measurement. Do not sum these as a hard
memory limit or infer worker capacity. Measure cold loading, combined residency and
worker replication on the target host. Keep only the profiles actually in use loaded.
Do not distribute .venv, cpu_env, raw records or train/test CSVs with the runtime.

## Fatiha | Isolated ML evidence and replay

The [consolidated CSV](MODEL_COMPARISON.csv) keeps distinct task-specific columns.
Its 26 rows cover two partitions per experiment. Blanks mean unavailable or
inapplicable. Filter by module and split before analysis. No combined predictive
ranking is meaningful. Ratios are fractions. B's proxy columns refer to general
Fraud. C's unprefixed coverage in source files concerns supported labels, and
HS4 accuracy and F1 columns in the consolidated file are conditional on coverage.

Use the [final report](ML_FINAL_REPORT.md) for model selection and limitations.
The five notebooks include saved figures. Raw data, archived runs, training scripts
and benchmark replay tools remain in the research workspace. CSV source paths
refer to that workspace. The following protocol describes the recorded measurements.

Hardware: Intel Core i5-8350U, four physical cores, eight logical processors,
15.85 GiB installed RAM, Windows 11, Python 3.12.7. One native thread per numerical
library, sequential isolated processes. Peak RSS sampling every 10 ms may miss short
peaks. CPU percentage is process time / wall time relative to one logical core.
The separate T4 training log is not a CPU timing baseline.

A and B use 10 warmups and 100 timed predictions on validation examples. A starts
with a prepared one-row DataFrame and includes feature extraction. B starts with
an eligible payload. C uses 10 warmups and 300 timed validation descriptions with
a fixed supported declaration, then 10 overlapping batches of 128. Single calls
include text processing, ranking and abstention. Batch timings include probabilities
but exclude top-k and request assembly. Single throughput is reciprocal mean time.
The C comparison reports medians across three processes per model, including median
p95. Do not pool p95s as a request-level percentile. Full hardware-independent timing
reproduction is impossible. The validation replay uses different process baselines
from the original A/B fitting runs. Never use a training command to reproduce timing
in the preserved project.

Infrastructure timing must be collected separately. Distinguish cold start,
serialization, network, queuing, concurrency, container limits and complete request
latency from these model-only measurements. The replay has no HTTP or load generator.

## Published inventory

- `.gitattributes`
- `.gitignore`
- `ML_FINAL_REPORT.md`
- `ML_HANDOVER.md`
- `MODEL_COMPARISON.csv`
- `artifacts/commodity/C1.joblib`
- `artifacts/commodity/C2.joblib`
- `artifacts/commodity/distilbert/cpu_v1/distilbert_fp32.onnx`
- `artifacts/commodity/distilbert/cpu_v1/distilbert_int8.onnx`
- `artifacts/commodity/distilbert/selected/config.json`
- `artifacts/commodity/distilbert/selected/decision.json`
- `artifacts/commodity/distilbert/selected/labels.json`
- `artifacts/commodity/distilbert/selected/tokenizer.json`
- `artifacts/fraud/forest.joblib`
- `artifacts/valuation/isolation_forest.joblib`
- `customs_ml/__init__.py`
- `customs_ml/commodity.py`
- `customs_ml/data.py`
- `customs_ml/fraud.py`
- `customs_ml/inference.py`
- `customs_ml/valuation.py`
- `deployment_manifest.json`
- `notebooks/01_EDA.ipynb`
- `notebooks/02_valuation_anomaly.ipynb`
- `notebooks/03_commodity_nlp.ipynb`
- `notebooks/04_distilbert_colab.ipynb`
- `notebooks/05_commodity_cpu.ipynb`
- `requirements-ml-core.txt`
- `requirements-ml-onnx.txt`
- `requirements-ml.txt`
- `smoke_ml.py`
