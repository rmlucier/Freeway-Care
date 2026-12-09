package church.freeway.care.sync

import java.time.OffsetDateTime

/** Pure pieces of sync, kept free of Android so they run as plain JVM tests. */
object SyncLogic {
    const val PAGE = 500
    const val EPOCH = "1970-01-01T00:00:00+00:00"

    /** The newest updated_at in a page, or the old cursor when the page is empty. Compares instants, not strings. */
    fun nextCursor(old: String, page: List<PersonRow>): String =
        (page.map { it.updatedAt } + old).maxBy { OffsetDateTime.parse(it).toInstant() }

    /** A full page means there may be more rows waiting. */
    fun hasMore(page: List<PersonRow>) = page.size >= PAGE

    /** Upload batches stay small so one bad row can't stall the whole queue for long. */
    fun <T> batches(items: List<T>, size: Int = 50): List<List<T>> = items.chunked(size)
}
