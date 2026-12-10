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
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.res.painterResource
import church.freeway.care.R
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay

// FWC brand guide (Feb 2023): deep green #004945, teal #027975, gold #B78A2D, black #191919, gray #4D4D4D, off-white #F4F4F4.
// Dark-mode tints and container/surface steps are derived (the guide has no dark mode). Every text pair is ≥ 4.5:1.
// Gold is an accent only: never small text on light surfaces.
private val Light = lightColorScheme(
    primary = Color(0xFF004945),
    onPrimary = Color(0xFFFFFFFF),
    primaryContainer = Color(0xFFCFE6E4),
    onPrimaryContainer = Color(0xFF004945),
    secondary = Color(0xFF027975),
    onSecondary = Color(0xFFFFFFFF),
    secondaryContainer = Color(0xFFD3ECEA),
    onSecondaryContainer = Color(0xFF00302D),
    tertiary = Color(0xFFB78A2D),
    onTertiary = Color(0xFF191919),
    tertiaryContainer = Color(0xFFF3E3C2),
    onTertiaryContainer = Color(0xFF191919),
    background = Color(0xFFF4F4F4),
    onBackground = Color(0xFF191919),
    surface = Color(0xFFFFFFFF),
    onSurface = Color(0xFF191919),
    surfaceVariant = Color(0xFFE3E3E3),
    onSurfaceVariant = Color(0xFF4D4D4D),
    surfaceTint = Color(0xFF004945),
    inverseSurface = Color(0xFF2E2E2E),
    inverseOnSurface = Color(0xFFF4F4F4),
    inversePrimary = Color(0xFF6CC5BF),
    outline = Color(0xFF7A7A7A),
    outlineVariant = Color(0xFFD0D0D0),
    surfaceBright = Color(0xFFFFFFFF),
    surfaceDim = Color(0xFFDADADA),
    surfaceContainerLowest = Color(0xFFFFFFFF),
    surfaceContainerLow = Color(0xFFFAFAFA),
    surfaceContainer = Color(0xFFEFEFEF),
    surfaceContainerHigh = Color(0xFFE9E9E9),
    surfaceContainerHighest = Color(0xFFE3E3E3),
)

private val Dark = darkColorScheme(
    primary = Color(0xFF6CC5BF),
    onPrimary = Color(0xFF00302D),
    primaryContainer = Color(0xFF004945),
    onPrimaryContainer = Color(0xFFF4F4F4),
    secondary = Color(0xFF8CCFCA),
    onSecondary = Color(0xFF00302D),
    secondaryContainer = Color(0xFF0F4F4B),
    onSecondaryContainer = Color(0xFFD3ECEA),
    tertiary = Color(0xFFDDB563),
    onTertiary = Color(0xFF191919),
    tertiaryContainer = Color(0xFF5A4410),
    onTertiaryContainer = Color(0xFFF6E3B8),
    background = Color(0xFF191919),
    onBackground = Color(0xFFF4F4F4),
    surface = Color(0xFF232323),
    onSurface = Color(0xFFF4F4F4),
    surfaceVariant = Color(0xFF383838),
    onSurfaceVariant = Color(0xFFC4C4C4),
    surfaceTint = Color(0xFF6CC5BF),
    inverseSurface = Color(0xFFE6E6E6),
    inverseOnSurface = Color(0xFF2E2E2E),
    inversePrimary = Color(0xFF004945),
    outline = Color(0xFF8E8E8E),
    outlineVariant = Color(0xFF444444),
    surfaceBright = Color(0xFF3A3A3A),
    surfaceDim = Color(0xFF191919),
    surfaceContainerLowest = Color(0xFF141414),
    surfaceContainerLow = Color(0xFF1F1F1F),
    surfaceContainer = Color(0xFF232323),
    surfaceContainerHigh = Color(0xFF2D2D2D),
    surfaceContainerHighest = Color(0xFF383838),
)

// Brand type is Usual (commercial, no app license); Nunito Sans (SIL OFL) is the agreed stand-in.
private val Nunito = FontFamily(
    Font(R.font.nunito_sans_light, FontWeight.Light), Font(R.font.nunito_sans_regular, FontWeight.Normal),
    Font(R.font.nunito_sans_semibold, FontWeight.SemiBold), Font(R.font.nunito_sans_bold, FontWeight.Bold),
    Font(R.font.nunito_sans_extrabold, FontWeight.ExtraBold),
)
private val BaseType = Typography()
private fun TextStyle.brand(w: FontWeight) = copy(fontFamily = Nunito, fontWeight = w)
private val AppType = Typography(
    displayLarge = BaseType.displayLarge.brand(FontWeight.ExtraBold), displayMedium = BaseType.displayMedium.brand(FontWeight.ExtraBold),
    displaySmall = BaseType.displaySmall.brand(FontWeight.ExtraBold), headlineLarge = BaseType.headlineLarge.brand(FontWeight.ExtraBold),
    headlineMedium = BaseType.headlineMedium.brand(FontWeight.ExtraBold), headlineSmall = BaseType.headlineSmall.brand(FontWeight.ExtraBold),
    titleLarge = BaseType.titleLarge.brand(FontWeight.Bold), titleMedium = BaseType.titleMedium.brand(FontWeight.Bold),
    titleSmall = BaseType.titleSmall.brand(FontWeight.Bold).copy(letterSpacing = 0.4.sp),
    bodyLarge = BaseType.bodyLarge.brand(FontWeight.Normal), bodyMedium = BaseType.bodyMedium.brand(FontWeight.Normal),
    bodySmall = BaseType.bodySmall.brand(FontWeight.Normal), labelLarge = BaseType.labelLarge.brand(FontWeight.SemiBold),
    labelMedium = BaseType.labelMedium.brand(FontWeight.SemiBold), labelSmall = BaseType.labelSmall.brand(FontWeight.SemiBold),
)

/** The stacked Freeway Church logo, tinted to the text colour (black on light, off-white on dark). */
@Composable
fun ChurchLogo(modifier: Modifier = Modifier) = androidx.compose.foundation.Image(
    painterResource(R.drawable.ic_freeway_church_stack), contentDescription = "Freeway Church",
    colorFilter = androidx.compose.ui.graphics.ColorFilter.tint(MaterialTheme.colorScheme.onBackground), modifier = modifier)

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

/** The brand bar: deep green (#004945) with off-white content, in light and dark. */
object BrandBar { val container = Color(0xFF004945); val content = Color(0xFFF4F4F4) }

/** Light status-bar icons over the green bar; dark icons over light screens (sign-in, lock) in light mode. */
@Composable
fun StatusBarIcons(lightIcons: Boolean) {
    val view = androidx.compose.ui.platform.LocalView.current
    if (view.isInEditMode) return
    androidx.compose.runtime.SideEffect {
        val window = view.context.activity()?.window ?: return@SideEffect
        androidx.core.view.WindowCompat.getInsetsController(window, view).isAppearanceLightStatusBars = !lightIcons
    }
}

/** The FC mark, tinted to the bar's content colour. */
@Composable
fun FcMark(modifier: Modifier = Modifier, tint: Color = BrandBar.content) = androidx.compose.foundation.Image(
    painterResource(R.drawable.ic_fc_mark), contentDescription = null,
    colorFilter = androidx.compose.ui.graphics.ColorFilter.tint(tint), modifier = modifier)
