-- One row per tag of a competency taxonomy, with its path from the taxonomy root.
-- Deleted tags stay: the tag sink sends no deletes.
select
    tag.id as tag_id,
    tag.taxonomy as taxonomy_id,
    tag.value as competency,
    -- openedx-core's lineage ends with the tag itself; xapi-db-load's test tags
    -- leave it out, so add it when missing.
    arrayDistinct(
        arrayPushBack(JSONExtract(tag.lineage, 'Array(String)'), tag.value)
    ) as lineage_values,
    arrayStringConcat(lineage_values, ' > ') as competency_path,
    -- A parent competency rolls up from its sub-competencies.
    tag.id in (
        select parent
        from {{ ASPECTS_EVENT_SINK_DATABASE }}.dim_most_recent_tags final
        where parent != 0
    ) as is_parent
from {{ ASPECTS_EVENT_SINK_DATABASE }}.dim_most_recent_tags as tag final
where
    tag.taxonomy in (
        select id
        from {{ ASPECTS_EVENT_SINK_DATABASE }}.dim_most_recent_taxonomies final
        where taxonomy_type = 'competency'
    )
