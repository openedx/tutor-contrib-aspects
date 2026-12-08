FROM python:3.12

WORKDIR /app

COPY --from=ghcr.io/astral-sh/uv:0.10.8 /uv /uvx /bin/
ENV PATH="/root/.local/bin/:$PATH"
COPY ./requirements.txt /app/requirements.txt

RUN uv pip install -r /app/requirements.txt --system
RUN git clone --depth 1 -b {{ DBT_BRANCH }} {{ DBT_REPOSITORY }} aspects-dbt

WORKDIR /app/aspects-dbt
# aspects-dbt pins its Python requirements in uv.lock. Older versions and
# some forks list them in requirements.txt instead.
RUN if [ -e uv.lock ]; then \
      uv export --quiet --frozen --no-dev --no-emit-project -o /tmp/dbt-requirements.txt \
      && uv pip install -r /tmp/dbt-requirements.txt --system; \
    else \
      uv pip install -r requirements.txt --system; \
    fi
RUN dbt deps

WORKDIR /app
