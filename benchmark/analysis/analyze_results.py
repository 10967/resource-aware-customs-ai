import argparse
from pathlib import Path

import matplotlib.pyplot as plt
import pandas as pd


def main():
    parser = argparse.ArgumentParser(
        description="Analyse les statistiques CSV de Locust."
    )
    parser.add_argument(
        "--input",
        required=True,
        help="Chemin du fichier Locust *_stats.csv"
    )
    parser.add_argument(
        "--duration-seconds",
        type=float,
        required=True,
        help="Durée réelle de mesure, en secondes (hors warm-up)"
    )
    parser.add_argument(
        "--output-dir",
        default="benchmark/results/processed",
        help="Dossier de sortie"
    )
    args = parser.parse_args()

    input_file = Path(args.input)
    output_dir = Path(args.output_dir)

    if not input_file.is_file():
        raise FileNotFoundError(f"Fichier introuvable : {input_file}")

    if args.duration_seconds <= 0:
        raise ValueError("La durée doit être strictement positive.")

    output_dir.mkdir(parents=True, exist_ok=True)

    data = pd.read_csv(input_file)

    required_columns = {
        "Name",
        "Request Count",
        "Failure Count",
        "Average Response Time",
        "95%",
        "99%"
    }

    missing = required_columns - set(data.columns)
    if missing:
        raise ValueError(
            f"Colonnes manquantes dans le CSV : {sorted(missing)}"
        )

    aggregated = data[data["Name"] == "Aggregated"]

    if aggregated.empty:
        raise ValueError(
            "Ligne 'Aggregated' introuvable dans le CSV Locust."
        )

    row = aggregated.iloc[0]

    total_requests = int(row["Request Count"])
    failed_requests = int(row["Failure Count"])
    successful_requests = total_requests - failed_requests

    error_rate = (
        failed_requests / total_requests * 100
        if total_requests > 0 else 0
    )

    successful_throughput = (
        successful_requests / args.duration_seconds
    )

    summary = pd.DataFrame([{
        "total_requests": total_requests,
        "successful_requests": successful_requests,
        "failed_requests": failed_requests,
        "error_rate_percent": error_rate,
        "mean_latency_ms": row["Average Response Time"],
        "p95_latency_ms": row["95%"],
        "p99_latency_ms": row["99%"],
        "successful_throughput_req_s": successful_throughput,
        "measurement_duration_seconds": args.duration_seconds
    }])

    output_csv = output_dir / f"{input_file.stem}_analysis.csv"
    summary.to_csv(output_csv, index=False)

    latency_values = [
        row["Average Response Time"],
        row["95%"],
        row["99%"]
    ]

    plt.figure(figsize=(8, 5))
    plt.bar(
        ["Mean", "P95", "P99"],
        latency_values
    )
    plt.ylabel("Latency (ms)")
    plt.title("API response latency")
    plt.tight_layout()

    output_plot = output_dir / f"{input_file.stem}_latency.png"
    plt.savefig(output_plot, dpi=150)
    plt.close()

    print("Analyse terminée.")
    print(f"Résumé : {output_csv}")
    print(f"Graphique : {output_plot}")
    print(summary.to_string(index=False))


if __name__ == "__main__":
    main()