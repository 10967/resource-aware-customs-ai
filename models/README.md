
# Machine Learning Model - Customs Risk Analysis

## 1. Model Information

- Algorithm: Random Forest Classifier
- Configuration: class_weight="balanced"
- Task: Binary Classification
- Objective: Identify potentially risky customs declarations.

## 2. Deliverables

- model.joblib: Complete trained pipeline, decision threshold and input columns.
- metrics.json: Evaluation metrics on the test dataset.

## 3. Model Usage

```python
import joblib
import pandas as pd

package = joblib.load("model.joblib")

pipeline = package["pipeline"]
threshold = package["threshold"]
input_columns = package["input_columns"]

input_data = pd.DataFrame(
    [your_input_data],
    columns=input_columns
)

probability = pipeline.predict_proba(input_data)[:, 1][0]
prediction = int(probability >= threshold)

print("Risk probability:", probability)
print("Prediction:", prediction)
```
