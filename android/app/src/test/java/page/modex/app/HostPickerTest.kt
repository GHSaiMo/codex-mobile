package page.modex.app

import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test

class HostPickerTest {
    @Before
    fun pinSimplifiedChineseLocale() {
        L10n.setLanguage(L10n.AppLang.ZH)
    }

    @After
    fun resetLocale() {
        L10n.setLanguage(L10n.AppLang.SYSTEM)
    }
    @Test
    fun testsAbsoluteMenuCoordinatesAndAddRow() {
        val menu = HostMenu(320f, 150f, 500f, 3, 2f)
        assertNull(menu.index(300f, 160f))
        assertNull(menu.index(380f, 112f))
        assertEquals(0, menu.index(500f, 193f))
        assertEquals(1, menu.index(500f, 301f))
        assertEquals(2, menu.index(500f, 405f))
        assertEquals(3, menu.index(500f, 508f))
        assertNull(menu.index(380f, 620f))
    }

    @Test
    fun neverImpliesIdleWhenTheGatewayHasMorePages() {
        fun snapshot(vararg rows: Obj, cursor: String = "", changed: Boolean = false) =
            Snapshot(
                fields(
                    "connected" to true,
                    "chats" to rows.toList(),
                    "cursor" to cursor,
                    "accountChanged" to changed,
                    "projects" to emptyList<String>(),
                )
            )
        assertEquals("空闲", snapshot().hostStatus())
        assertEquals("已连接", snapshot(cursor = "page").hostStatus())
        val rows =
            arrayOf(
                fields("id" to "first", "state" to "question", "active" to true),
                fields("id" to "second", "active" to true),
                fields("id" to "third", "unread" to true),
            )
        assertEquals("1+ 待确认 · 1+ 工作中", snapshot(*rows, cursor = "page").hostStatus())
        assertEquals("授权已暂停", snapshot(*rows, changed = true).hostStatus())
    }
}
