{#- Predicates on a course_key column, from the dashboard's Organization and
    Course filters (native filters and cross-filters): include them after a
    WHERE clause, in a query on one table or CTE with a course_key column.

    They read only the courses the filters select, early: Superset applies the
    filters again on the dataset's rows, but only after every CTE has been
    computed for every course. They narrow the rows and never decide them, so
    the results are the same. A filter that selects the empty value (rows without
    a course) is not pushed: those rows have no course_key to match. Course names
    are compared escaped, as the datasets show them (COMPETENCY_DASHBOARD.html_text).
    A list of courses (a pathway, for example) is one more predicate here.

    Only IN and == filters are pushed: they select the values they list. Any other
    operator is left to Superset's outer filter. filter_values() drops the operator,
    so it would push a table search (course_name ILIKE 'text%') or an exclusion
    (org NOT IN (...)) as IN, and that IN would drop every row the filter keeps. -#}
{% raw -%}
{%- set competency_orgs = [] -%}
{%- set competency_course_names = [] -%}
{%- for column, selected in [
    ("org", competency_orgs),
    ("course_name", competency_course_names),
] %}
    {%- for f in get_filters(column) if f.get("op") in ("IN", "==") %}
        {%- set _ = selected.extend(
            f.get("val")
            if f.get("val") is iterable and f.get("val") is not string
            else [f.get("val")]
        ) %}
    {%- endfor %}
{%- endfor %}
{%- if competency_orgs and "" not in competency_orgs %}
    and coalesce(
        get_org_from_course_url(course_key), get_org_from_ccx_course_url(course_key), ''
    )
    in {{ clickhouse_where_in(competency_orgs) }}
{%- endif %}
{%- if competency_course_names and "" not in competency_course_names %}
    and course_key in (
        select course_key
        from {% endraw %} {{ ASPECTS_EVENT_SINK_DATABASE }}.dim_course_names{% raw %}
        where
            {% endraw %} {{ COMPETENCY_DASHBOARD.html_text("course_name") }}{% raw %}
            in {{ clickhouse_where_in(competency_course_names) }}
    )
{%- endif %}
{%- endraw %}
