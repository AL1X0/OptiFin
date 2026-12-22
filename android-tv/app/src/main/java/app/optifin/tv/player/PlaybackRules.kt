package app.optifin.tv.player

import kotlin.math.abs

/** Lecture coupée en cours de route : flux terminé trop tôt (réseau, serveur) ou vraie fin ? */
class CutDetector {
    /** Position de la dernière reprise : une nouvelle coupure au même endroit n'est plus une coupure. */
    private var recoveredAt: Long? = null

    fun canRecover(positionMs: Long): Boolean = recoveredAt?.let { abs(positionMs - it) > PROGRESS_MS } ?: true

    /** Flux terminé avant la fin annoncée ; 2 % de marge (10 s à 1 min) pour les durées approximatives. */
    fun isCut(positionMs: Long, durationMs: Long): Boolean {
        if (durationMs <= 0 || !canRecover(positionMs)) return false
        return positionMs < durationMs - (durationMs / 50).coerceIn(10_000, 60_000)
    }

    fun recovering(positionMs: Long) {
        recoveredAt = positionMs
    }

    fun reset() {
        recoveredAt = null
    }

    private companion object {
        const val PROGRESS_MS = 5_000L
    }
}

/** Sauts répétés (touche maintenue) : chacun part de la cible du précédent, pas de la position encore affichée. */
class SeekAccumulator(private val now: () -> Long = System::currentTimeMillis) {
    private var target = 0L
    private var at = Long.MIN_VALUE / 2

    fun next(positionMs: Long, deltaMs: Long, durationMs: Long): Long {
        val from = if (now() - at < WINDOW_MS) target else positionMs
        val wanted = (from + deltaMs).coerceAtLeast(0)
        // Durée encore inconnue : pas de borne haute (sinon le saut ramenait au début).
        return remember(if (durationMs > 0) wanted.coerceAtMost((durationMs - 1000).coerceAtLeast(0)) else wanted)
    }

    fun remember(positionMs: Long): Long {
        target = positionMs
        at = now()
        return positionMs
    }

    private companion object {
        const val WINDOW_MS = 1_200L
    }
}
