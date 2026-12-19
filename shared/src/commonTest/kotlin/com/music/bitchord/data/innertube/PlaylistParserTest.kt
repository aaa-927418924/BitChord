package com.music.bitchord.data.innertube

import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.add
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * Playlist response shapes that differ from a plain public playlist:
 * owned playlists can carry a separate "Suggestions" shelf whose own
 * continuation must never be counted as playlist tracks, and newer
 * continuation pages arrive under onResponseReceivedActions.
 */
class PlaylistParserTest {

    private fun runs(vararg text: String): JsonObject = buildJsonObject {
        put("runs", buildJsonArray {
            text.forEach { part -> add(buildJsonObject { put("text", JsonPrimitive(part)) }) }
        })
    }

    private fun row(videoId: String, setVideoId: String?, title: String = "Song $videoId"): JsonObject =
        buildJsonObject {
            put("musicResponsiveListItemRenderer", buildJsonObject {
                put("playlistItemData", buildJsonObject {
                    put("videoId", JsonPrimitive(videoId))
                    setVideoId?.let { put("playlistSetVideoId", JsonPrimitive(it)) }
                })
                put("flexColumns", buildJsonArray {
                    add(buildJsonObject {
                        put("musicResponsiveListItemFlexColumnRenderer", buildJsonObject {
                            put("text", runs(title))
                        })
                    })
                    add(buildJsonObject {
                        put("musicResponsiveListItemFlexColumnRenderer", buildJsonObject {
                            put("text", runs("Artist"))
                        })
                    })
                })
            })
        }

    private fun continuationItem(token: String): JsonObject = buildJsonObject {
        put("continuationItemRenderer", buildJsonObject {
            put("continuationEndpoint", buildJsonObject {
                put("continuationCommand", buildJsonObject { put("token", JsonPrimitive(token)) })
            })
        })
    }

    private fun playlistShelf(vararg items: JsonObject): JsonObject = buildJsonObject {
        put("musicPlaylistShelfRenderer", buildJsonObject {
            put("contents", buildJsonArray { items.forEach { add(it) } })
        })
    }

    private fun suggestionsShelf(title: String, vararg rows: JsonObject): JsonObject = buildJsonObject {
        put("musicShelfRenderer", buildJsonObject {
            put("title", runs(title))
            put("contents", buildJsonArray {
                rows.forEach { add(it) }
                add(continuationItem("SUGGESTIONS_REFRESH_TOKEN"))
            })
        })
    }

    @Test
    fun `owned playlist keeps suggestions out of songs and takes only the playlist token`() {
        val response = buildJsonObject {
            put("contents", buildJsonObject {
                put("twoColumnBrowseResultsRenderer", buildJsonObject {
                    put("secondaryContents", buildJsonObject {
                        put("sectionListRenderer", buildJsonObject {
                            put("contents", buildJsonArray {
                                add(playlistShelf(
                                    row("aaaaaaaaaaa", "SET1"),
                                    row("bbbbbbbbbbb", "SET2"),
                                    continuationItem("PLAYLIST_PAGE_2"),
                                ))
                                add(suggestionsShelf(
                                    "Suggestions",
                                    row("ccccccccccc", "FAKE3"),
                                    row("aaaaaaaaaaa", "FAKE1"),
                                ))
                            })
                        })
                    })
                })
            })
        }

        val parsed = assertNotNull(InnertubeParser.parsePlaylistShelf(response))
        assertEquals(listOf("aaaaaaaaaaa", "bbbbbbbbbbb"), parsed.songs.map { it.videoId })
        assertEquals(listOf("ccccccccccc"), parsed.suggested.map { it.videoId })
        assertEquals("PLAYLIST_PAGE_2", parsed.continuation)
    }

    @Test
    fun `suggestions sectionListContinuation is suggested rows, never songs or more playlist pages`() {
        val response = buildJsonObject {
            put("continuationContents", buildJsonObject {
                put("sectionListContinuation", buildJsonObject {
                    put("contents", buildJsonArray {
                        add(suggestionsShelf(
                            "Suggestions",
                            row("ddddddddddd", null),
                            row("eeeeeeeeeee", null),
                        ))
                    })
                })
            })
        }

        val parsed = assertNotNull(InnertubeParser.parsePlaylistShelf(response))
        assertTrue(parsed.songs.isEmpty())
        assertEquals(listOf("ddddddddddd", "eeeeeeeeeee"), parsed.suggested.map { it.videoId })
        assertNull(parsed.continuation)
    }

    @Test
    fun `appended continuation items under onResponseReceivedActions are playlist songs`() {
        val response = buildJsonObject {
            put("onResponseReceivedActions", buildJsonArray {
                add(buildJsonObject {
                    put("appendContinuationItemsAction", buildJsonObject {
                        put("continuationItems", buildJsonArray {
                            add(row("fffffffffff", "SET9"))
                            add(row("ggggggggggg", "SET10"))
                            add(continuationItem("PLAYLIST_PAGE_3"))
                        })
                    })
                })
            })
        }

        val parsed = assertNotNull(InnertubeParser.parsePlaylistShelf(response))
        assertEquals(listOf("fffffffffff", "ggggggggggg"), parsed.songs.map { it.videoId })
        assertTrue(parsed.suggested.isEmpty())
        assertEquals("PLAYLIST_PAGE_3", parsed.continuation)
    }

    @Test
    fun `classic playlist continuation and empty continuation still parse`() {
        val classic = buildJsonObject {
            put("continuationContents", buildJsonObject {
                put("musicPlaylistShelfContinuation", buildJsonObject {
                    put("contents", buildJsonArray {
                        add(row("hhhhhhhhhhh", "SET11"))
                        add(continuationItem("PLAYLIST_PAGE_4"))
                    })
                })
            })
        }
        val parsedClassic = assertNotNull(InnertubeParser.parsePlaylistShelf(classic))
        assertEquals(listOf("hhhhhhhhhhh"), parsedClassic.songs.map { it.videoId })
        assertEquals("PLAYLIST_PAGE_4", parsedClassic.continuation)

        val empty = buildJsonObject {
            put("continuationContents", buildJsonObject {
                put("musicPlaylistShelfContinuation", buildJsonObject {})
            })
        }
        val parsedEmpty = assertNotNull(InnertubeParser.parsePlaylistShelf(empty))
        assertTrue(parsedEmpty.songs.isEmpty())
        assertTrue(parsedEmpty.suggested.isEmpty())
        assertNull(parsedEmpty.continuation)
    }

    @Test
    fun `album page without a playlist shelf stays out of the playlist parser`() {
        val response = buildJsonObject {
            put("contents", buildJsonObject {
                put("twoColumnBrowseResultsRenderer", buildJsonObject {
                    put("secondaryContents", buildJsonObject {
                        put("sectionListRenderer", buildJsonObject {
                            put("contents", buildJsonArray {
                                add(suggestionsShelf("Album", row("iiiiiiiiiii", null)))
                            })
                        })
                    })
                })
            })
        }
        assertNull(InnertubeParser.parsePlaylistShelf(response))
    }
}
