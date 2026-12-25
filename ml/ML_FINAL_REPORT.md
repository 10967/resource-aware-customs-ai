# Final ML report | Resource-Aware AI Infrastructure for Customs Risk Analysis

**Radwa · Machine Learning · 24 December 2026**

The experimental release contains three separate decision-support tasks. Use A,
B and C1 as the integration candidates. Retain the alternatives for CPU, memory
and latency studies. These designations preserve the original validation decisions.
There is no common predictive score across the tasks and no authorization for
automated customs decisions.

[Integration guide](ML_HANDOVER.md) · [Artifact manifest](deployment_manifest.json) ·
[Consolidated results](MODEL_COMPARISON.csv)

## A | Supervised fraud classification

The synthetic dataset contains 54,000 records and 22 fields. Stratified seed-42
splits yield 34,560 fit, 8,640 validation and 10,800 historical test records.
Six numeric and ten categorical features use training-only imputation, scaling and
one-hot encoding. The targets and party/declaration identifiers are excluded.
Each candidate has independent preprocessing. Thresholds maximize validation
precision at recall >= 0.70 on a 0.10–0.70 grid with 0.05 steps. Among eligible
models within 0.01 of the highest validation F1, prefer lower median latency,
then training RSS and file size. Only the standard forest qualified in this run.

|Historical test|Threshold|Accuracy|Precision|Recall|F1|ROC-AUC|AP|Median ms|
|---|---:|---:|---:|---:|---:|---:|---:|---:|
|Logistic regression|.20|.6370|.3425|.7413|.4685|.7408|.4485|24.75|
|Standard forest|.25|.8315|.5868|.7413|.6550|.8732|.7368|34.85|
|Balanced forest|.25|.8064|.5388|.7147|.6144|.8547|.6924|37.69|
|XGBoost|.50|.6067|.3204|.7336|.4460|.7204|.4212|30.91|

The selected 150-tree forest flagged 1,728 of 2,331 positives, missed 603 and
flagged 1,217 negatives. It trades a 229.74 MiB package for improved precision
at the selected operating point. The balanced variant uses 150 trees with balanced
class weights. Logistic regression has a 1,000-iteration cap. XGBoost uses 300 trees,
depth 5, learning rate .05, row/column fractions .8 and a fit-only class ratio.

The original exploration and Colab model comparison consulted the historical test.
Replaying the original split does not make it independent. Repeat traders may appear
across splits. Synthetic data may reflect selection bias from inspected declarations.
These scores are unsuitable for estimating real enforcement impact. A new prospective
test with realistic prevalence, costs and drift checks is needed.

## B | Unsupervised valuation anomalies

A and B share row partitions. Exclude nonpositive or nonfinite price/mass pairs.
506 invalid rows include 396 zero masses. 34,247 fit rows remain. Inputs are
log assessed KRW value, log net kg, log KRW/kg, signed deviation from the peer
median and MAD-normalized deviation. Fit peer references only on eligible training
data. Fall back from HS6 to HS4, HS2 and global when fewer than 20 observations
or near-zero dispersion prevent a reliable reference. Only 1,006 of 8,547
scored validation examples had an HS6-level reference.

Each forest uses 100 trees and seed 42. Only three codes qualified for the hybrid
experiment with 500 or more fit rows. Use the smallest saved size then lowest
latency among configurations within 0.25 percentage points of the closest
validation workload to the experimental 5% target. General Fraud labels are
excluded from training and configuration selection.

|Configuration|Validation alert rate|Historical alert rate|Fit seconds|Median ms|
|---|---:|---:|---:|---:|
|Global 1%|1.19%|1.10%|1.09|37.37|
|Global 5%|4.95%|5.23%|0.97|39.34|
|Global 10%|10.07%|9.93%|0.92|53.94|
|Hybrid 5%|4.87%|5.13%|2.84|50.16|

The selected forest flagged 560 of 10,700 scored historical declarations
(5.19% of all 10,800). Of these, 143 had a low relative price, 318 a high price
and 99 an undetermined direction. The other three configurations are available as
experiment records only. Different contamination settings change the threshold
without changing the global ordering.

No reliable valuation-specific labels exist. The historical ROC-AUC of .4593
and average precision of .1975 against general Fraud do not demonstrate useful
general fraud ranking. At the top 5% inspection budget proxy precision was .1701
versus .2167 prevalence. Do not interpret alerts as under-invoicing, calibrated
probabilities or validated inspection capacity. Broad reference groups mix products.
Route invalid amounts separately. Require expert review of comparable goods and
actual adjudicated valuations before operational interpretation.

## C | HS4 classification from English product descriptions

The CBP release uses AI extraction from rulings. Its annotations were not
independently verified. Structural checks covered 120 sampled records, including
49 from multi-code decisions. Official source access was blocked. No annotation
error rate was established. The frozen manifest records the pre-approval state.
The later research approval allowed experiments under this limitation only.

The harmonization process infers HS edition by year, retains unique HS4 destinations
under the 2022 reference and removes special chapters, ambiguous records and suspected
target leaks. Filtering may make examples easier. Shared decisions, normalized texts
and detected near matches are grouped before splitting. No overlap with HSCodeComp
was detected by the lexical rule. Paraphrases and extraction artifacts remain possible.
39,135 descriptions in 25,942 groups yield 27,335 training, 5,840 validation and
5,960 internal test rows. Restrict fitting to 23,147 rows across 197 of 887 observed
headings with at least 20 independent training groups. Validation uses disjoint tuning,
calibration and threshold groups of 2,889, 1,476 and 1,475 respectively.

C1 and C2 use 30,000 float32 sparse TF-IDF unigrams and bigrams, min_df 2 and
sublinear term frequency. C1 uses SAGA logistic regression with C=4. C2 uses ReLU
layers of 128 and 64 units with Adam, learning rate .005, batch 1,024. Both MLP
trials reached 16 epochs without declared convergence. On tuning rows, fixed-197
macro F1 was .5852 for C1 and .5826 for C2. Preserve C1 as primary. DistilBERT
used 128 tokens, AdamW 2e-5 and effective batch 32. Colab selected epoch 3 with
fixed-197 tuning macro F1 .4414. The same checkpoint feeds both ONNX variants.

|Model|Internal accuracy|Internal macro F1|Internal top 5|External accuracy|External macro F1|External top 5|
|---|---:|---:|---:|---:|---:|---:|
|C1|.7335|.6229|.9386|.4342|.3454|.7683|
|C2|.7244|.6357|.9059|.3674|.2935|.6514|
|C3 PyTorch / ONNX FP32|.6935|.4470|.9167|.4509|.3467|.7724|
|C4 ONNX INT8|.6902|.4483|.9179|.4426|.3374|.7662|

This table covers supported examples only. Macro F1 averages headings present
in the split. Coverage was 4,920/5,960 internally and 479/632 externally.
C1 overall accuracy including unknown headings was 60.55% internally and 32.91%
externally. Its abstention rate increased from 53.61% to 83.39%. Among accepted
responses, accuracy dropped from 89.37% to 60.00%. Unknown headings accounted
for 114 accepted internal and 8 accepted external errors. The evaluation has no
oracle for unknown classes. The interface also abstains on an unsupported declared
code, but real declared/corrected pairs were unavailable to evaluate this behavior.

The internal and external tests were already examined during C1/C2 research.
The C3/C4 study reused them without tuning on them. Generalization to real trade
descriptions is uncertain. The external C3 advantage over C1 amounts to eight
additional correct first suggestions. C3 accepted only 47 external rows, of which
27 were correct. None of these evaluations establishes real misclassification
fraud detection, finer HS6 correctness or reliable automatic acceptance.

### CPU comparison within C

|Profile|Deployment MiB|Peak RSS MiB|Median ms|p95 ms|Single requests/s|
|---|---:|---:|---:|---:|---:|
|C1|23.60|199.52|16.06|19.84|60.87|
|C2|59.98|213.48|1.98|3.52|467.62|
|C3 PyTorch|256.68|816.58|110.13|190.47|8.60|
|C3 ONNX FP32|256.79|458.18|79.11|121.75|12.34|
|C4 INT8|133.47|334.25|51.00|79.28|18.83|

C1 is compact and strong for top-k review. C2 is the latency alternative.
PyTorch and ONNX FP32 agreed on top-one, top-five membership and abstention on
all 6,592 test rows. INT8 reduced deployment bytes by 48.02%, median latency by
35.53% and median peak RSS by 27.05% against ONNX FP32. The accuracy reductions
were 0.33 and 0.84 percentage points respectively. INT8 changed 339 internal
and 62 external first choices. There were also 116 and 7 changes in acceptance status
across the corresponding populations. Dynamic quantization can vary with batching.

The GPU loop took 745.26 seconds on a Tesla T4 and peaked at 1,695.05 MiB allocated
GPU memory. C1 and C2 selected CPU fits took 44.57 and 57.90 seconds. These runs
used different hardware and training protocols. Use the common CPU inference study
for deployment decisions. No end-to-end infrastructure measurements are claimed.

## Release checks and remaining responsibilities

The handover inventory records ten executable profiles and 26 task/split rows.
The original model, data, notebook and result inventory has SHA-256 hashes taken
at handover. Earlier stored hashes were checked where available. For A and B the
new hashes provide a baseline from this handover onward. Replaying saved predictions
against archived metrics supplies an additional consistency check.

The inference-only test run passed 26 tests. One test explicitly requiring a new
Isolation Forest fit was skipped. The B fixture loaded the saved model. All ten
profiles were exercised with Python calls. No training or backend work was performed.
The model owner delivers evidence and adapters. Backend contracts, deployment
capacity and end-to-end benchmarking remain separate team responsibilities.
