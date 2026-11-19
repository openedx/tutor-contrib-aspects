"""
Statuses, colours and shared SQL of the Competency dashboard.

Templates read this module as the COMPETENCY_DASHBOARD variable (see plugin.py):
the queries, datasets, charts and dashboard CSS, and the Superset colour scheme.
Superset has no way to share a value between assets, so this is the one place to
change a status name, its order or a colour.

The SQL helpers return ClickHouse expressions; their arguments are SQL expressions
too, such as a column name.
"""

# Mastery statuses, in the order of effort they show: charts, legends, the Status
# filter and the learner table use this order. "Available" means openedx-core has
# no status row for the learner.
STATUSES = ("Available", "Partially Attempted", "Not Demonstrated", "Demonstrated")

# openedx-core MasteryStatus ids. Not in effort order: Not Demonstrated
# (AttemptedNotDemonstrated) is 10 but ranks above Partially Attempted.
STATUS_IDS = {"Not Demonstrated": 10, "Partially Attempted": 20, "Demonstrated": 30}
DEMONSTRATED = STATUS_IDS["Demonstrated"]
NOT_DEMONSTRATED = STATUS_IDS["Not Demonstrated"]

STATUS_COLORS = {
    "Available": "#CBD5E1",
    "Partially Attempted": "#0A67A3",
    "Not Demonstrated": "#741420",
    "Demonstrated": "#3FA36F",
}

# Assessment results (one criterion) are drawn as tinted chips and bars, not as
# status squares: text on a fill needs darker text and a lighter fill than the
# status colours, so Met and Below rule have their own shades of green and red.
RESULT_COLORS = {
    "met_text": "#1E5E3A",
    "met_border": "#2E7D4F",
    "met_fill": "#E3F1E9",
    "met_bar": "#D7EEDF",
    "below_text": "#8A1C2B",
    "below_border": "#B42335",
    "below_fill": "#F8E1E4",
    "below_bar": "#F6D9DD",
    "neutral_text": "#5B6676",
    "neutral_border": "#D5DAE1",
    "neutral_fill": "#EEF0F2",
}

TEXT_COLOR = "#1C2430"
MUTED_TEXT_COLOR = "#8A94A3"
ATTEMPTED_BAR_COLOR = "#DCE8F5"
NOT_ATTEMPTED_BAR_COLOR = "#ECEEF1"

# The "Rule: ..." label under each gradebook column header. The dashboard CSS
# finds the gradebook's table by this colour (GRADEBOOK_TABLE): Superset gives
# the chart a different element id on every install. Keep it unique to that label.
RULE_LABEL_COLOR = "#1F6FA8"
GRADEBOOK_TABLE = f'table.pvtTable:has(span[style*="{RULE_LABEL_COLOR}"])'


def _string_array(values) -> str:
    """
    Return a ClickHouse array literal of strings.
    """
    return "[" + ", ".join(f"'{value}'" for value in values) + "]"


def status_label(status_id: str) -> str:
    """
    Return the status name for an openedx-core status id; Available for 0 or NULL.

    A left join with no status row gives 0, so a missing status reads Available.
    """
    names = [name for name in STATUSES if name in STATUS_IDS]
    ids = ", ".join(str(STATUS_IDS[name]) for name in names)
    return (
        f"transform(toUInt8(ifNull({status_id}, 0)), [{ids}], "
        f"{_string_array(names)}, 'Available')"
    )


def status_names() -> str:
    """
    Return every status name, in STATUSES order, as a ClickHouse array.
    """
    return _string_array(STATUSES)


def status_rank(status: str) -> str:
    """
    Return the status's position in STATUSES, from 1 (Available) to 4.
    """
    return f"indexOf({_string_array(STATUSES)}, {status})"


def status_color(status: str) -> str:
    """
    Return the status's colour.
    """
    return (
        f"transform({status}, {_string_array(STATUSES)}, "
        f"{_string_array(STATUS_COLORS[name] for name in STATUSES)}, "
        f"'{STATUS_COLORS['Available']}')"
    )


def uses_competency_status(
    course_key: str, is_parent: str, assessments_total: str, competency_status_id: str
) -> str:
    """
    Return whether a row shows the competency-level status instead of its course's.

    The course status is shown, except for:
    - rows without a course;
    - a parent competency with no assessments of its own in the course: core has
      no course status for it and rolls it up from its sub-competencies;
    - a parent competency core marked Demonstrated: core demonstrates a parent once
      every sub-competency is, whatever its own assessments, and that wins.
    Both competency datasets use this, so the Status filter means the same in each.
    """
    return (
        f"({course_key} = '' or ({is_parent} and ({assessments_total} = 0 "
        f"or {competency_status_id} = {DEMONSTRATED})))"
    )


def shown_status(
    course_key: str,
    is_parent: str,
    assessments_total: str,
    competency_status_id: str,
    course_status_id: str,
) -> str:
    """
    Return the name of the status a row shows, as chosen by uses_competency_status.
    """
    uses = uses_competency_status(
        course_key, is_parent, assessments_total, competency_status_id
    )
    return status_label(f"if({uses}, {competency_status_id}, {course_status_id})")


def html_text(text: str) -> str:
    """
    Return text with < and > escaped, so tables that render HTML show it as text.

    The dashboard's tables render HTML, and Superset's sanitizer keeps links,
    images and inline styles, so a name with markup in it could add a tracking
    image or a page-wide link. Escaping < and > alone stops any tag while
    leaving & and quotes as they are, so the usual names stay unchanged in
    filters and charts. Apply it once, where a name leaves a query, so every
    dataset carries the same value and cross-filters match.
    """
    return f"replaceAll(replaceAll({text}, '<', '&lt;'), '>', '&gt;')"


def learner_name(actor_id: str, users: str | None = "users") -> str:
    """
    Return the learner's name, or a stand-in when the event sink has none.

    Falls back to the username, then to the first 8 characters of the actor id,
    so a learner without PII is neither a blank row nor merged with others in
    the gradebook. users is the alias of the joined dim_user_pii, or None when
    PII is off and the query joins no PII: every learner gets the stand-in.
    Escaped with html_text: the LMS rejects < and > in names, but not on every
    path that creates an account.
    """
    if users is None:
        return html_text(f"left({actor_id}, 8)")
    return html_text(
        f"multiIf(not empty({users}.name), {users}.name, "
        f"not empty({users}.username), {users}.username, left({actor_id}, 8))"
    )


# HTML cells of the assessment tables. Superset sorts an HTML column as text, so
# each sortable cell starts with a hidden, zero-padded sort key.


def _sort_key(number: str, width: int) -> str:
    """
    Return a hidden span holding number zero-padded to width, to sort HTML cells.
    """
    return (
        f"'<span style=\"display:none\">', "
        f"leftPad(toString({number}), {width}, '0'), '</span>'"
    )


def share_bar(learners: str, text_color: str, bar_color: str) -> str:
    """
    Return a cell with a learner count and its share of all the row's learners.

    Reads like "16 · 76% of enrolled", over a bar as wide as the share. learners
    is an aggregate, such as uniqExactIf(actor_id, attempted); the share divides
    it by every learner in the row's group.
    """
    share = f"100 * {learners} / greatest(uniqExact(actor_id), 1)"
    bar_style = (
        f"margin:0;padding:1px 8px;line-height:18px;border-radius:3px;"
        f"color:{text_color};background:linear-gradient(to right, {bar_color} "
    )
    return f"""concat(
    {_sort_key(learners, 8)},
    '<div style="{bar_style}',
    toString(round({share}, 1)),
    '%, transparent 0)">',
    toString({learners}),
    '<span style="color:{MUTED_TEXT_COLOR}"> · ',
    toString(round({share})),
    '% of enrolled</span></div>'
)"""


def average_grade_bar() -> str:
    """
    Return a cell with the average counted grade, against the group's mastery rule.

    The fill is the average and a dark tick marks the rule threshold. When the
    average fails the rule the cell is red and says how ("below rule" for an "or
    higher" rule). Rules other than Grade have no threshold: no tick, no verdict.
    A dash, sorted first, when no learner has a counted grade.
    """
    average = "avgIf(highest_grade, has_counted_grade)"
    rule_op = "any(rule_op)"
    rule = "max(rule_value) * 100"
    meets = (
        f"multiIf({rule_op} = 'gte', {average} >= max(rule_value), "
        f"{rule_op} = 'lte', {average} <= max(rule_value), "
        f"{rule_op} = 'eq', {average} = max(rule_value), true)"
    )
    verdict = (
        f"multiIf({meets}, '', {rule_op} = 'gte', ' · below rule', "
        f"{rule_op} = 'lte', ' · above rule', ' · not met')"
    )
    met, below = RESULT_COLORS["met_text"], RESULT_COLORS["below_text"]
    met_bar, below_bar = RESULT_COLORS["met_bar"], RESULT_COLORS["below_bar"]
    tick = (
        f"if(empty({rule_op}), '', concat('linear-gradient(to right, transparent calc(', "
        f"toString({rule}), '% - 2px), {TEXT_COLOR} calc(', toString({rule}), "
        f"'% - 2px), {TEXT_COLOR} ', toString({rule}), '%, transparent ', "
        f"toString({rule}), '%), '))"
    )
    return f"""if(
    countIf(has_counted_grade) = 0,
    '<span style="display:none">-1</span><span style="color:{MUTED_TEXT_COLOR}">—</span>',
    concat(
        {_sort_key(f"round({average} * 1000)", 6)},
        '<div style="margin:0;padding:1px 8px;line-height:18px;border-radius:3px;',
        if({meets}, 'color:{met};', 'color:{below};font-weight:700;'),
        'background:',
        {tick},
        'linear-gradient(to right, ',
        if({meets}, '{met_bar}', '{below_bar}'),
        ' ',
        toString(round({average} * 100, 1)),
        '%, transparent 0)">',
        toString(round({average} * 100)),
        '%',
        {verdict},
        '</div>'
    )
)"""


def grade_chip(criterion_status: str, grade: str) -> str:
    """
    Return a gradebook cell: the learner's grade and the assessment result.

    grade is a fraction or NULL; it is left out when NULL.
    """
    percent = (
        f"if(isNull({grade}), '', concat('<b style=\"color:{TEXT_COLOR}\">', "
        f"toString(round({grade} * 100)), '%</b>&nbsp;&nbsp;'))"
    )
    chip = "display:inline-block;padding:2px 8px;border-radius:3px;white-space:nowrap"
    colors = RESULT_COLORS

    def styled(fill: str, border: str, text: str) -> str:
        style = f"{chip};background:{fill};{border};color:{text}"
        return f'\'<div style="text-align:left"><span style="{style}">\''

    met = styled(
        colors["met_fill"],
        f"border-left:3px solid {colors['met_border']}",
        colors["met_text"],
    )
    below = styled(
        colors["below_fill"],
        f"border-left:3px solid {colors['below_border']}",
        colors["below_text"],
    )
    neutral = styled(
        colors["neutral_fill"],
        f"border:1px solid {colors['neutral_border']}",
        colors["neutral_text"],
    )
    return f"""multiIf(
    {criterion_status} = 'Met',
    concat({met}, {percent}, '<b>&#10003; Met</b></span></div>'),
    {criterion_status} = 'Below rule',
    concat({below}, {percent}, '<b>&#10005; Below rule</b></span></div>'),
    concat({neutral}, {percent}, {criterion_status}, '</span></div>')
)"""
