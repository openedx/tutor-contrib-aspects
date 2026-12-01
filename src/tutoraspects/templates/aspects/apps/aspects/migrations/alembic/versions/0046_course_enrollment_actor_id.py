from alembic import op

revision = "0046"
down_revision = "0045"
branch_labels = None
depends_on = None
on_cluster = " ON CLUSTER '{{CLICKHOUSE_CLUSTER_NAME}}' " if "{{CLICKHOUSE_CLUSTER_NAME}}" else ""
replacing_engine = (
    "ReplicatedReplacingMergeTree"
    if "{{CLICKHOUSE_CLUSTER_NAME}}"
    else "ReplacingMergeTree"
)
merge_engine = "ReplicatedMergeTree" if "{{CLICKHOUSE_CLUSTER_NAME}}" else "MergeTree"


def upgrade():
    # The course_enrollment sink wrote username and user_id whatever
    # ASPECTS_ENABLE_PII said, and neither truncate-on-init nor user retirement
    # cleared them (https://github.com/openedx/tutor-contrib-aspects/issues/1403).
    # Drop the table rather than copy it: a copy would keep the usernames, and
    # actor_id can't be filled in ClickHouse when PII is off, because external_id
    # is empty then. Enrollments are empty until they are dumped again:
    #   dump_data_to_clickhouse --object course_enrollment --force
    op.execute(
        f"""
        DROP TABLE IF EXISTS {{ ASPECTS_EVENT_SINK_DATABASE }}.course_enrollment
        {on_cluster} SYNC;
        """
    )
    # Learners are identified only by their xAPI actor_id, as in
    # pathway_enrollment, so the table holds no PII. One row per learner and
    # course run, the latest dump winning, so the nightly full dump doesn't keep
    # every copy. Sink inserts are positional CSV: the column order must match
    # platform-plugin-aspects' CourseEnrollmentSerializer field order.
    op.execute(
        f"""
        CREATE TABLE IF NOT EXISTS {{ ASPECTS_EVENT_SINK_DATABASE }}.course_enrollment
        {on_cluster}
        (
            id Int32 NOT NULL,
            course_key String NOT NULL,
            created String NOT NULL,
            is_active Bool NOT NULL,
            mode LowCardinality(String) NOT NULL,
            dump_id UUID NOT NULL,
            time_last_dumped DateTime64(6, 'UTC') NOT NULL,
            actor_id String NOT NULL
        ) ENGINE {replacing_engine}(time_last_dumped)
        ORDER BY (course_key, actor_id);
        """
    )


def downgrade():
    # Restores the 0036 schema, empty: the usernames are not brought back.
    op.execute(
        f"""
        DROP TABLE IF EXISTS {{ ASPECTS_EVENT_SINK_DATABASE }}.course_enrollment
        {on_cluster} SYNC;
        """
    )
    op.execute(
        f"""
        CREATE TABLE IF NOT EXISTS {{ ASPECTS_EVENT_SINK_DATABASE }}.course_enrollment
        {on_cluster}
        (
            id Int32 NOT NULL,
            course_key String NOT NULL,
            created String NOT NULL,
            is_active Bool NOT NULL,
            mode LowCardinality(String) NOT NULL,
            username String NOT NULL,
            user_id Int32 NOT NULL,
            dump_id UUID NOT NULL,
            time_last_dumped String NOT NULL
        ) ENGINE {merge_engine}
        ORDER BY (course_key, user_id, time_last_dumped)
        PRIMARY KEY (course_key, user_id, time_last_dumped);
        """
    )
