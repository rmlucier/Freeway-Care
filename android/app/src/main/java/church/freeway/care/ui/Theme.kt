package church.freeway.care.ui

import android.provider.Settings
import androidx.compose.animation.AnimatedVisibilityScope
import androidx.compose.animation.BoundsTransform
import androidx.compose.animation.ExperimentalSharedTransitionApi
import androidx.compose.animation.SharedTransitionScope
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Shapes
import androidx.compose.material3.Text
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay

// Warm, calm palette: slate teal + clay, on paper-white. Every surface role is set so nothing falls back to Material's purple.
private val Light = lightColorScheme(
    primary = Color(0xFF2E5E6E), onPrimary = Color.White, primaryContainer = Color(0xFFCDE6EE), onPrimaryContainer = Color(0xFF0B2A33),
    secondary = Color(0xFF9A5B2E), onSecondary = Color.White, secondaryContainer = Color(0xFFFBE2CF), onSecondaryContainer = Color(0xFF35190A),
    tertiary = Color(0xFF4F6B45), onTertiary = Color.White, tertiaryContainer = Color(0xFFD5EBCB), onTertiaryContainer = Color(0xFF13240E),
    background = Color(0xFFFBF9F6), onBackground = Color(0xFF1C1B1A), surface = Color(0xFFFBF9F6), onSurface = Color(0xFF1C1B1A),
    surfaceVariant = Color(0xFFE7E3DC), onSurfaceVariant = Color(0xFF4A4740), surfaceTint = Color(0xFF2E5E6E),
    inverseSurface = Color(0xFF31302D), inverseOnSurface = Color(0xFFF4F0EA), inversePrimary = Color(0xFF9BCBDB),
    outline = Color(0xFF7B776F), outlineVariant = Color(0xFFD2CDC4),
    surfaceBright = Color(0xFFFBF9F6), surfaceDim = Color(0xFFDCD8D1), surfaceContainerLowest = Color.White,
    surfaceContainerLow = Color(0xFFF6F3EE), surfaceContainer = Color(0xFFF1EDE7), surfaceContainerHigh = Color(0xFFEBE7E0),
    surfaceContainerHighest = Color(0xFFE5E1DA),
)

private val Dark = darkColorScheme(
    primary = Color(0xFF9BCBDB), onPrimary = Color(0xFF003541), primaryContainer = Color(0xFF154655), onPrimaryContainer = Color(0xFFCDE6EE),
    secondary = Color(0xFFF0BD93), onSecondary = Color(0xFF512A0A), secondaryContainer = Color(0xFF6E3F19), onSecondaryContainer = Color(0xFFFBE2CF),
    tertiary = Color(0xFFB9CFAF), onTertiary = Color(0xFF263520), tertiaryContainer = Color(0xFF384B31), onTertiaryContainer = Color(0xFFD5EBCB),
    background = Color(0xFF141312), onBackground = Color(0xFFE6E2DC), surface = Color(0xFF141312), onSurface = Color(0xFFE6E2DC),
    surfaceVariant = Color(0xFF4A4740), onSurfaceVariant = Color(0xFFCDC8BF), surfaceTint = Color(0xFF9BCBDB),
    inverseSurface = Color(0xFFE6E2DC), inverseOnSurface = Color(0xFF31302D), inversePrimary = Color(0xFF2E5E6E),
    outline = Color(0xFF969189), outlineVariant = Color(0xFF4A4740),
    surfaceBright = Color(0xFF3A3936), surfaceDim = Color(0xFF141312), surfaceContainerLowest = Color(0xFF0F0E0D),
    surfaceContainerLow = Color(0xFF1C1B19), surfaceContainer = Color(0xFF201F1D), surfaceContainerHigh = Color(0xFF2B2A27),
    surfaceContainerHighest = Color(0xFF363431),
)

private val BaseType = Typography()
private val AppType = BaseType.copy(
    headlineMedium = BaseType.headlineMedium.copy(fontWeight = FontWeight.SemiBold),
    headlineSmall = BaseType.headlineSmall.copy(fontWeight = FontWeight.SemiBold),
    titleLarge = BaseType.titleLarge.copy(fontWeight = FontWeight.SemiBold),
    titleMedium = BaseType.titleMedium.copy(fontWeight = FontWeight.SemiBold),
    titleSmall = BaseType.titleSmall.copy(fontWeight = FontWeight.SemiBold, letterSpacing = 0.4.sp),
)

private val AppShapes = Shapes(
    extraSmall = RoundedCornerShape(6.dp), small = RoundedCornerShape(10.dp), medium = RoundedCornerShape(16.dp),
    large = RoundedCornerShape(22.dp), extraLarge = RoundedCornerShape(28.dp),
)

/** Spacing scale used across screens so padding is consistent. */
object Space { val xs = 4.dp; val s = 8.dp; val m = 12.dp; val l = 16.dp; val xl = 24.dp }

/** All motion stays at or under 300 ms. */
/** NAV = moving between screens, kept snappy. In-screen touches stay at or under 300 ms. */
object Motion { const val NAV = 120; const val SHORT = 180; const val MEDIUM = 240; const val LONG = 300 }

/** True when the phone's "Remove animations" (animator duration scale 0) is on. Custom delays and shared elements check it. */
val LocalReduceMotion = compositionLocalOf { false }

@OptIn(ExperimentalSharedTransitionApi::class)
val LocalSharedScope = compositionLocalOf<SharedTransitionScope?> { null }
val LocalNavScope = compositionLocalOf<AnimatedVisibilityScope?> { null }

@Composable
fun FreewayTheme(content: @Composable () -> Unit) {
    val ctx = LocalContext.current
    val reduce = remember {
        runCatching { Settings.Global.getFloat(ctx.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f }.getOrDefault(false)
    }
    MaterialTheme(colorScheme = if (isSystemInDarkTheme()) Dark else Light, typography = AppType, shapes = AppShapes) {
        CompositionLocalProvider(LocalReduceMotion provides reduce, content = content)
    }
}

/** Lets a nav destination take part in shared-element transitions (People → Person). */
@Composable
fun ProvideNavScope(scope: AnimatedVisibilityScope, content: @Composable () -> Unit) =
    CompositionLocalProvider(LocalNavScope provides scope, content = content)

/** Shared element between screens, keyed by e.g. "avatar-<personId>". No-op outside a nav transition or with animations off. */
@OptIn(ExperimentalSharedTransitionApi::class)
@Composable
fun Modifier.shared(key: String): Modifier {
    val s = LocalSharedScope.current ?: return this
    val v = LocalNavScope.current ?: return this
    if (LocalReduceMotion.current) return this
    val state = s.rememberSharedContentState(key)
    return with(s) { this@shared.sharedBounds(state, v, boundsTransform = BoundsTransform { _, _ -> tween(Motion.NAV, easing = FastOutSlowInEasing) }) }
}

/**
 * First-appearance entrance for list rows: fade + small rise, staggered 30 ms by position (first 8 rows only).
 * Plays once per row; scrolling back doesn't replay it.
 */
@Composable
fun Modifier.enterAnim(index: Int): Modifier {
    val reduce = LocalReduceMotion.current
    var played by rememberSaveable { mutableStateOf(reduce || index > 8) }
    val a = remember { Animatable(if (played) 1f else 0f) }
    LaunchedEffect(Unit) {
        if (!played) { delay(index * 30L); a.animateTo(1f, tween(Motion.MEDIUM, easing = FastOutSlowInEasing)); played = true }
    }
    return this.graphicsLayer { alpha = a.value; translationY = (1f - a.value) * 16.dp.toPx() }
}

/** Initials in a soft circle. Stands in until PCO photos are on the phone. */
@Composable
fun PersonAvatar(name: String, modifier: Modifier = Modifier, size: Dp = 40.dp) {
    val initials = name.split(" ").filter { it.isNotBlank() }.take(2).joinToString("") { it.first().uppercase() }
    Box(modifier.size(size).clip(CircleShape).background(MaterialTheme.colorScheme.primaryContainer), contentAlignment = Alignment.Center) {
        Text(initials, color = MaterialTheme.colorScheme.onPrimaryContainer,
            style = if (size >= 56.dp) MaterialTheme.typography.titleLarge else MaterialTheme.typography.labelLarge)
    }
}
