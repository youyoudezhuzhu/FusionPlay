package com.airplayreceiver.desktop.backend

import java.nio.file.Files
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Test

class MiPlaySyncOffsetSettingsTest {
    @Test
    fun defaultsToZeroAndPersistsSignedValue() = runBlocking {
        val directory = Files.createTempDirectory("fusionplay-miplay-sync-test-")
        val settingsPath = directory.resolve("settings.json")
        try {
            val store = SettingsStore(settingsPath)
            assertEquals(0, store.load().miPlaySyncOffsetMs)

            store.save(AppSettings(miPlaySyncOffsetMs = -140))
            assertEquals(-140, store.load().miPlaySyncOffsetMs)

            store.save(AppSettings(miPlaySyncOffsetMs = 220))
            assertEquals(220, store.load().miPlaySyncOffsetMs)
        } finally {
            Files.deleteIfExists(settingsPath)
            Files.deleteIfExists(directory)
        }
    }

    @Test
    fun validationClampsToOneSecondEachWay() {
        assertEquals(
            -AppSettings.MAX_MIPLAY_SYNC_OFFSET_MS,
            AppSettings(miPlaySyncOffsetMs = -5_000).validated().miPlaySyncOffsetMs,
        )
        assertEquals(
            AppSettings.MAX_MIPLAY_SYNC_OFFSET_MS,
            AppSettings(miPlaySyncOffsetMs = 5_000).validated().miPlaySyncOffsetMs,
        )
        assertEquals(
            0,
            AppSettings(miPlaySyncOffsetMs = 0).validated().miPlaySyncOffsetMs,
        )
    }
}
