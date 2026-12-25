from pathlib import Path
from hashlib import sha256
from urllib.request import urlopen

import pandas as pd

URL = "https://raw.githubusercontent.com/Maurice-Betzel/Customs-Declaration-Datasets/en/data/df_syn_eng.csv"
CSV = Path(__file__).resolve().parents[1] / "data/raw/github.csv"


def load_data(path=CSV):
    frame = pd.read_csv(path)
    if frame.shape != (54000, 22) or not frame["Fraud"].isin([0, 1]).all():
        raise ValueError("Unexpected dataset shape or target")
    return frame


if __name__ == "__main__":
    from io import BytesIO

    with urlopen(URL, timeout=60) as response:
        content = response.read()
    if sha256(content).hexdigest() != "cb6984e165994f7c92958113b9a3c86a5f5f6891ad23192fc23f39301b537767":
        raise ValueError("Source checksum changed")
    load_data(BytesIO(content))
    CSV.parent.mkdir(parents=True, exist_ok=True)
    with CSV.open("xb") as output:
        output.write(content)
    print(CSV, sha256(content).hexdigest())
