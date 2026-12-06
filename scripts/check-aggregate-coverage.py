#!/usr/bin/env python3
"""Gate da cobertura agregada das dependências do monólito (sem app/common).

O ``jacoco:check`` do ``raiji-app`` mede apenas o bundle do próprio app. Este
script lê o ``jacoco.csv`` produzido por ``jacoco:report-aggregate`` no
``raiji-app``. Atenção: esse agregado cobre as dependências do app
(``raiji-security``, ``raiji-users``, ``raiji-rides`` e ``raiji-deliveries``),
mas NÃO inclui o próprio ``raiji-app`` nem o ``raiji-common`` (não são
projetos agregados pelo goal). O script reprova o build quando a cobertura de
LINHAS fica abaixo do mínimo configurado.

A meta do projeto é 80%. O mínimo padrão é 0.78 porque o agregado atual é
~78,2%; ele só deve subir quando a suíte realmente cobrir mais código. O
valor real medido é sempre impresso para não confundir baseline com meta.

Uso:
    python3 scripts/check-aggregate-coverage.py [jacoco.csv] [--minimum 0.78]

O mínimo também pode vir da variável de ambiente
``AGGREGATE_COVERAGE_MINIMUM`` (aceita fração, ex.: 0.78, ou percentual,
ex.: 78).
"""
from __future__ import annotations

import argparse
import csv
import os
import sys
from pathlib import Path

GOAL = 0.80
DEFAULT_MINIMUM = 0.78
DEFAULT_CSV = Path("raiji-app/target/site/jacoco-aggregate/jacoco.csv")


def parse_minimum(value: float) -> float:
    """Aceita 0.78 (fração) ou 78 (percentual) e valida o intervalo."""
    minimum = value / 100.0 if value > 1.0 else value
    if not 0.0 <= minimum <= 1.0:
        raise ValueError(f"mínimo inválido: {value!r} (use 0.78 ou 78)")
    return minimum


def read_totals(path: Path) -> tuple[int, int, int, int]:
    """Retorna (linhas cobertas, linhas totais, branches cobertas, branches totais)."""
    try:
        with path.open(newline="", encoding="utf-8-sig") as handle:
            reader = csv.DictReader(handle)
            headers = set(reader.fieldnames or [])
            required = {"LINE_MISSED", "LINE_COVERED"}
            missing = required - headers
            if missing:
                raise ValueError(
                    f"CSV sem as colunas {', '.join(sorted(missing))}; "
                    f"colunas encontradas: {', '.join(sorted(headers)) or '(nenhuma)'}"
                )

            line_missed = line_covered = branch_missed = branch_covered = 0
            for row in reader:
                line_missed += int(row["LINE_MISSED"] or 0)
                line_covered += int(row["LINE_COVERED"] or 0)
                # Branches são informativas: o gate é de linhas. Alguns relatórios
                # antigos podem não trazer as colunas, por isso são opcionais.
                branch_missed += int(row.get("BRANCH_MISSED") or 0)
                branch_covered += int(row.get("BRANCH_COVERED") or 0)
    except FileNotFoundError:
        raise ValueError(f"arquivo não encontrado: {path}") from None
    except (csv.Error, OSError, TypeError, ValueError) as exc:
        raise ValueError(f"não foi possível ler {path}: {exc}") from exc

    return line_covered, line_missed + line_covered, branch_covered, branch_missed + branch_covered


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Falha se a cobertura agregada de linhas ficar abaixo do mínimo.",
    )
    parser.add_argument(
        "csv",
        nargs="?",
        type=Path,
        default=DEFAULT_CSV,
        help=f"CSV do jacoco:report-aggregate (padrão: {DEFAULT_CSV})",
    )
    parser.add_argument(
        "--minimum",
        "-m",
        type=float,
        default=float(os.environ.get("AGGREGATE_COVERAGE_MINIMUM", DEFAULT_MINIMUM)),
        help="mínimo de linhas como fração (0.78) ou percentual (78); padrão: 0.78",
    )
    args = parser.parse_args(argv)

    try:
        minimum = parse_minimum(args.minimum)
        line_covered, line_total, branch_covered, branch_total = read_totals(args.csv)
    except ValueError as exc:
        print(f"ERRO no gate de cobertura agregada: {exc}", file=sys.stderr)
        return 2

    if line_total == 0:
        print(f"ERRO no gate de cobertura agregada: {args.csv} não tem linhas contabilizadas", file=sys.stderr)
        return 2

    coverage = line_covered / line_total
    print(f"Cobertura agregada de linhas: {coverage * 100:.2f}% ({line_covered}/{line_total})")
    if branch_total:
        print(
            f"Cobertura agregada de branches: {branch_covered / branch_total * 100:.2f}% "
            f"({branch_covered}/{branch_total}) — informativa"
        )
    print(
        f"Meta do projeto: {GOAL * 100:.2f}% | mínimo deste gate: {minimum * 100:.2f}% "
        f"(baseline atual; a meta de 80% é acompanhada separadamente)"
    )

    if coverage + 1e-12 < minimum:
        print(
            f"FALHOU: cobertura agregada {coverage * 100:.2f}% < mínimo {minimum * 100:.2f}% "
            f"({line_covered}/{line_total} linhas)",
            file=sys.stderr,
        )
        return 1

    print("OK: cobertura agregada acima do mínimo do gate.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
