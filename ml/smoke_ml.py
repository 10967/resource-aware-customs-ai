"""Offline smoke test using existing examples, with no web framework or training."""
import argparse
import json
import os
os.environ["HF_HUB_OFFLINE"] = "1"
os.environ["TOKENIZERS_PARALLELISM"] = "false"
for variable in ("OMP_NUM_THREADS","OPENBLAS_NUM_THREADS","MKL_NUM_THREADS","BLIS_NUM_THREADS"):
    os.environ[variable] = "1"
from customs_ml.inference import load_model, classify_hs4, score_fraud, score_valuation

# Synthetic customs declaration 34131149. C uses an unrelated CBP training example.
DECLARATION = {
    "Date":"2020-01-01", "Office ID":20, "Import Type":11, "Import Use":21,
    "Payment Type":11, "Mode of Transport":10, "HS6 Code":"071080",
    "Country of Departure":"VN", "Country of Origin":"VN", "Tax Rate":27.0,
    "Tax Type":"A", "Country of Origin Indicator":"B", "Net Mass":24000.0,
    "Item Price":6364800.0,
}
DESCRIPTION = "Mozzarella cheese made from water buffalo milk."  # CBP row 1177


def smoke(profile):
    package = load_model(profile)
    if profile.startswith("A"):
        result = score_fraud(package, DECLARATION)
        assert result["decision"] == int(result["score"] >= result["threshold"])
        try:
            score_fraud(package, {})
        except ValueError:
            pass
        else:
            raise AssertionError("Missing data accepted")
    elif profile == "B":
        result = score_valuation(package, DECLARATION)
        assert result["is_anomaly"] == (result["anomaly_score"] > result["threshold"])
        invalid = score_valuation(package, {**DECLARATION, "Net Mass":0})
        assert invalid["is_anomaly"] is None and invalid["anomaly_score"] is None
    else:
        result = classify_hs4(package, DESCRIPTION, "040610")
        assert len(result["top_k_predictions"]) == 5
        assert result["predicted_hs_code"] == result["top_k_predictions"][0]["hs4"]
        unknown = classify_hs4(package, DESCRIPTION, "4009")
        assert unknown["abstained"] and unknown["is_mismatch"] is None
        assert unknown["top_k_predictions"] == result["top_k_predictions"]
    print(json.dumps({"profile":profile, "result":result},allow_nan=False))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("profiles", nargs="+")
    for profile in parser.parse_args().profiles:
        smoke(profile)
