package church.freeway.care.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.width
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Face
import androidx.compose.material.icons.filled.Favorite
import androidx.compose.material.icons.filled.Home
import androidx.compose.material.icons.filled.Info
import androidx.compose.material.icons.filled.AccountCircle
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.Person
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.Send
import androidx.compose.material.icons.filled.DateRange
import androidx.compose.material.icons.filled.Star
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import church.freeway.care.app
import church.freeway.care.auth.AppLock
import church.freeway.care.sync.SyncScheduler
import io.github.jan.supabase.auth.auth
import io.github.jan.supabase.auth.providers.builtin.Email
import io.github.jan.supabase.auth.status.SessionStatus
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import androidx.navigation.compose.composable
import androidx.navigation.compose.currentBackStackEntryAsState
import androidx.navigation.navArgument

@Composable
fun FreewayCareRoot(onUnlock: () -> Unit) {
    val app = LocalContext.current.app
    val status by app.supabase.auth.sessionStatus.collectAsState()
    val locked by AppLock.locked.collectAsState()
    val setPw by LaunchRequest.setPassword.collectAsState()
    // Surface sets the theme's background and text colour. Without it, sign-in and orientation show black text in dark mode.
    FreewayTheme { androidx.compose.material3.Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
        when (status) {
            is SessionStatus.Initializing -> Centered { CircularProgressIndicator() }
            // The lock covers the app instead of replacing it, so unlocking lands exactly where you left off
            // (screen, profile, tab, scroll). The app itself only starts after the first unlock.
            is SessionStatus.Authenticated -> if (setPw) SetNewPassword { LaunchRequest.setPassword.value = false }
                else androidx.compose.foundation.layout.Box(Modifier.fillMaxSize()) {
                    var started by remember { mutableStateOf(false) }   // not saveable: after process death, nothing loads behind the lock
                    if (!locked) started = true
                    if (started) HomeScreen()
                    if (locked) LockScreen(onUnlock)
                }
            else -> LoginScreen()
        }
    } }
}


@Composable
fun LoginScreen() {
    StatusBarIcons(lightIcons = androidx.compose.foundation.isSystemInDarkTheme())
    val app = LocalContext.current.app
    val scope = rememberCoroutineScope()
    var email by rememberSaveable { mutableStateOf("") }
    var password by remember { mutableStateOf("") }   // not saveable: never written to the saved-state bundle
    var error by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    var forgot by rememberSaveable { mutableStateOf(false) }
    if (forgot) { ForgotPassword(email, onDone = { forgot = false }); return }
    Centered {
        ChurchLogo(Modifier.padding(bottom = Space.xl).width(160.dp))
        Text("Freeway Care", style = MaterialTheme.typography.headlineMedium)
        OutlinedTextField(email, { email = it.trim() }, label = { Text("Email") }, singleLine = true,
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Email), modifier = Modifier.fillMaxWidth().padding(top = 24.dp))
        OutlinedTextField(password, { password = it }, label = { Text("Password") }, singleLine = true,
            visualTransformation = PasswordVisualTransformation(),
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password), modifier = Modifier.fillMaxWidth().padding(top = 8.dp))
        error?.let { Text(it, color = MaterialTheme.colorScheme.error, modifier = Modifier.padding(top = 8.dp)) }
        Button(enabled = !busy && email.isNotBlank() && password.isNotBlank(), modifier = Modifier.padding(top = 16.dp), onClick = {
            busy = true; error = null
            scope.launch {
                try {
                    app.supabase.auth.signInWith(Email) { this.email = email; this.password = password }
                    password = ""
                    AppLock.unlockAfterSignIn()
                    SyncScheduler.syncNow(app)
                } catch (e: Exception) {
                    error = "Sign-in failed. Check your email and password."
                } finally { busy = false }
            }
        }) { Text("Sign in") }
        androidx.compose.material3.TextButton(onClick = { forgot = true }) { Text("Forgot password?") }
    }
}

/** Emails a reset link. Opened on this phone, it comes back into the app (MainActivity), which asks for a new password. */
@Composable
fun ForgotPassword(startEmail: String, onDone: () -> Unit) {
    val app = LocalContext.current.app
    val scope = rememberCoroutineScope()
    var email by rememberSaveable { mutableStateOf(startEmail) }
    var msg by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    Centered {
        Text("Reset password", style = MaterialTheme.typography.headlineMedium)
        OutlinedTextField(email, { email = it.trim() }, label = { Text("Email") }, singleLine = true,
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Email), modifier = Modifier.fillMaxWidth().padding(top = 24.dp))
        Button(enabled = !busy && email.contains("@"), modifier = Modifier.padding(top = 16.dp), onClick = {
            busy = true; msg = null
            scope.launch {
                try { app.supabase.auth.resetPasswordForEmail(email, redirectUrl = "church.freeway.care://reset")
                      msg = "Check your email on this phone and tap the reset link. It opens Freeway Care." }
                catch (e: Exception) { msg = "Couldn't send the email. Wait a minute and try again." }
                finally { busy = false }
            }
        }) { Text("Email me a reset link") }
        msg?.let { Text(it, modifier = Modifier.padding(top = 8.dp)) }
        androidx.compose.material3.TextButton(onClick = onDone) { Text("Back to sign in") }
    }
}

/** After the reset link signs the person in: choose a new password before anything else. */
@Composable
fun SetNewPassword(onDone: () -> Unit) {
    StatusBarIcons(lightIcons = androidx.compose.foundation.isSystemInDarkTheme())
    val app = LocalContext.current.app
    val scope = rememberCoroutineScope()
    var pw by remember { mutableStateOf("") }   // never saveable
    var msg by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    Centered {
        Text("New password", style = MaterialTheme.typography.headlineMedium)
        OutlinedTextField(pw, { pw = it }, label = { Text("New password (8+ characters)") }, singleLine = true,
            visualTransformation = PasswordVisualTransformation(),
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password), modifier = Modifier.fillMaxWidth().padding(top = 24.dp))
        Button(enabled = !busy && pw.length >= 8, modifier = Modifier.padding(top = 16.dp), onClick = {
            busy = true; msg = null
            scope.launch {
                try { app.supabase.auth.updateUser { password = pw }; pw = ""; AppLock.unlockAfterSignIn(); onDone() }
                catch (e: Exception) { msg = "Couldn't save it. Try a longer password." }
                finally { busy = false }
            }
        }) { Text("Save password") }
        msg?.let { Text(it, color = MaterialTheme.colorScheme.error, modifier = Modifier.padding(top = 8.dp)) }
    }
}

@Composable
fun LockScreen(onUnlock: () -> Unit) {
    StatusBarIcons(lightIcons = androidx.compose.foundation.isSystemInDarkTheme())
    LaunchedEffect(Unit) { onUnlock() }
    androidx.activity.compose.BackHandler { }   // Back can't reach the app underneath while locked
    androidx.compose.material3.Surface(color = MaterialTheme.colorScheme.background, modifier = Modifier.fillMaxSize()) {
        Centered {
            ChurchLogo(Modifier.padding(bottom = Space.xl).width(160.dp))
            Text("Freeway Care", style = MaterialTheme.typography.headlineMedium)
            Text("Locked to keep care notes private", style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(top = Space.xs))
            Button(onClick = onUnlock, modifier = Modifier.padding(top = Space.xl)) { Text("Unlock") }
        }
    }
}

private val TOP_ROUTES = listOf("today", "people", "prayer", "promises", "levels", "rings", "ftoday", "families")

/** Set by MainActivity when the home-screen widget opens the app straight to a quick note. */
object LaunchRequest {
    val openNote = kotlinx.coroutines.flow.MutableStateFlow(false)
    val share = kotlinx.coroutines.flow.MutableStateFlow(false)
    val setPassword = kotlinx.coroutines.flow.MutableStateFlow(false)
    val route = kotlinx.coroutines.flow.MutableStateFlow<String?>(null)
}

private fun isTab(a: androidx.navigation.NavBackStackEntry, b: androidx.navigation.NavBackStackEntry) =
    a.destination.route in TOP_ROUTES && b.destination.route in TOP_ROUTES

private fun tabIcon(route: String): androidx.compose.ui.graphics.vector.ImageVector = with(androidx.compose.material.icons.Icons.Filled) {
    when (route) {
        "today", "ftoday" -> Home
        "people", "lpeople" -> Person
        "prayer" -> Favorite
        "promises" -> CheckCircle
        "levels" -> AccountCircle
        "rings" -> Star
        "families" -> Face
        else -> Info
    }
}

@OptIn(ExperimentalMaterial3Api::class, androidx.compose.animation.ExperimentalSharedTransitionApi::class)
@Composable
fun HomeScreen() {
    val app = LocalContext.current.app
    val scope = rememberCoroutineScope()
    val nav = androidx.navigation.compose.rememberNavController()
    val repo = remember { church.freeway.care.data.Repo(app) }
    var role by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(Unit) { SyncScheduler.syncNow(app); role = runCatching { repo.myRole() }.getOrNull() ?: "pastor" }
    // Orientation (§13b): until it's finished, it is the whole app.
    val orientRepo = remember { church.freeway.care.data.OrientationRepo(app) }
    var orient by remember { mutableStateOf<church.freeway.care.data.OrientationState?>(null) }
    var orientLoad by remember { mutableStateOf(0) }
    var firstLoad by remember { mutableStateOf(true) }
    LaunchedEffect(orientLoad) { orient = runCatching { orientRepo.state() }.getOrNull() }
    val o = orient
    if (o != null && (!o.done || o.practice)) {
        church.freeway.care.ui.OrientationScreen(o.step, o.role, welcomeBack = firstLoad,
            onFinished = { firstLoad = false; orientLoad++ })
        return
    }
    val openNote by LaunchRequest.openNote.collectAsState()
    LaunchedEffect(openNote) { if (openNote) { LaunchRequest.openNote.value = false; nav.navigate("note?source=widget") } }
    val openRoute by LaunchRequest.route.collectAsState()
    LaunchedEffect(openRoute, role) {
        val r = openRoute ?: return@LaunchedEffect
        if (role == null) return@LaunchedEffect
        LaunchRequest.route.value = null
        nav.navigate(if (r.startsWith("person:")) "person/${r.removePrefix("person:")}" else r)
    }
    val share by LaunchRequest.share.collectAsState()
    LaunchedEffect(share, role) { if (share && role != null && role in listOf("admin", "pastor")) { LaunchRequest.share.value = false; nav.navigate("share") } }
    val staff = role == "staff"
    // Kids/youth pastors: parent-first home, their families only (§10d.6)
    val family = role == "children_pastor" || role == "youth_pastor"
    val leader = role == "leader"
    val entry by nav.currentBackStackEntryAsState()
    val route = entry?.destination?.route ?: ""
    Scaffold(
        topBar = { Column {
            StatusBarIcons(lightIcons = true)
            val top = nav.previousBackStackEntry == null || route in TOP_ROUTES
            val barTitle = when {
                route.startsWith("person") -> "Person"; route.startsWith("note") -> "Quick note"
                route == "people" -> "People"; route == "prayer" -> "Prayer"
                route == "promises" -> "Promises"; route.startsWith("batch") -> "Batches"; route == "summary" -> "This week"
                route == "setup" -> "Setup"; route == "levels" -> "Care levels"; route == "rings" -> "Rings"; route == "vibe" -> "Vibe check"; route == "network" -> "Network"; route == "events" -> "Events"; route == "caretasks" -> "Care tasks"; route.startsWith("event/") -> "Who to invite"; route == "checkin" -> "Sunday check-in"; route == "share" -> "Who was that with?"; route == "families" -> "Families"; route.startsWith("family/") -> "Family"; route == "cue" -> "Parent cue"; route == "datarequests" -> "Data requests"; route == "audit" -> "Audit log"; route == "cleanup" -> "Clean up people"; route == "mylist" -> "Sort my list"; route == "lpeople" -> "My people"; route.startsWith("lperson/") -> "Person"; else -> "Today" }
            TopAppBar(
                colors = androidx.compose.material3.TopAppBarDefaults.topAppBarColors(containerColor = BrandBar.container,
                    titleContentColor = BrandBar.content, navigationIconContentColor = BrandBar.content, actionIconContentColor = BrandBar.content),
                title = { Row(verticalAlignment = Alignment.CenterVertically) {
                    // Tab screens carry the FC mark; pages you drill into carry a back arrow instead.
                    if (top) FcMark(Modifier.padding(end = Space.m).size(width = 34.dp, height = 24.dp))
                    Text(barTitle, style = MaterialTheme.typography.titleLarge.copy(fontWeight = androidx.compose.ui.text.font.FontWeight.ExtraBold),
                        maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis)
                } },
                navigationIcon = { if (!top) androidx.compose.material3.IconButton(onClick = { nav.popBackStack() }) {
                    androidx.compose.material3.Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back") } },
                actions = {
                    if ((role == "admin" || family) && !route.startsWith("batch")) androidx.compose.material3.IconButton(onClick = { nav.navigate("batches") }) {
                        androidx.compose.material3.Icon(Icons.Filled.Send, contentDescription = "Batches") }
                    if (staff && route != "summary") androidx.compose.material3.IconButton(onClick = { nav.navigate("summary") }) {
                        androidx.compose.material3.Icon(Icons.Filled.DateRange, contentDescription = "This week") }
                    if (!staff && !family && !leader && route != "rings") androidx.compose.material3.IconButton(onClick = { nav.navigate("rings") }) {
                        androidx.compose.material3.Icon(Icons.Filled.Star, contentDescription = "Rings") }
                    if (!route.startsWith("setup")) androidx.compose.material3.IconButton(onClick = { nav.navigate("setup") }) {
                        androidx.compose.material3.Icon(Icons.Filled.Settings, contentDescription = "Setup") }
                })
            church.freeway.care.update.UpdateBar()
        } },
        bottomBar = {
            NavigationBar {
                val tabs = if (leader) listOf("lpeople" to "My people") else if (family) listOf("ftoday" to "Today", "families" to "Families") else if (staff) listOf("levels" to "Care levels", "rings" to "Rings")
                    else listOf("today" to "Today", "people" to "People", "prayer" to "Prayer", "promises" to "Promises")
                tabs.forEach { (r, label) ->
                    NavigationBarItem(selected = route == r, icon = { androidx.compose.material3.Icon(tabIcon(r), contentDescription = null) },
                        label = { Text(label) }, onClick = {
                        nav.navigate(r) { popUpTo(nav.graph.startDestinationId) { saveState = true }; launchSingleTop = true; restoreState = true }
                    })
                }
            }
        },
        floatingActionButton = {
            if (!staff && !family && !leader && !route.startsWith("note")) androidx.compose.material3.ExtendedFloatingActionButton(
                onClick = { nav.navigate("note?source=app") },
                icon = { androidx.compose.material3.Icon(androidx.compose.material.icons.Icons.Filled.Edit, contentDescription = null) },
                text = { Text("Note") })
        },
    ) { pad ->
        val reduce = LocalReduceMotion.current
        if (role == null) Centered { CircularProgressIndicator() } else
        androidx.compose.animation.SharedTransitionLayout(Modifier.fillMaxSize()) { CompositionLocalProvider(LocalSharedScope provides this) {
        androidx.navigation.compose.NavHost(nav, startDestination = if (leader) "lpeople" else if (family) "ftoday" else if (staff) "levels" else "today", modifier = Modifier.padding(pad),
            // Snappy (Roy): tabs switch instantly; opening/closing a screen is a 120 ms fade. Nothing with animations off.
            enterTransition = { if (reduce || isTab(initialState, targetState)) EnterTransition.None else fadeIn(tween(Motion.NAV)) },
            exitTransition = { if (reduce || isTab(initialState, targetState)) ExitTransition.None else fadeOut(tween(Motion.NAV)) },
            popEnterTransition = { if (reduce || isTab(initialState, targetState)) EnterTransition.None else fadeIn(tween(Motion.NAV)) },
            popExitTransition = { if (reduce || isTab(initialState, targetState)) ExitTransition.None else fadeOut(tween(Motion.NAV)) }) {
            composable("today") { ProvideNavScope(this) { TodayScreen(onOpenPerson = { nav.navigate("person/$it") }, onNote = { nav.navigate("note?source=app&person=$it") },
                onSummary = { nav.navigate("summary") }, onEvents = { nav.navigate("events") },
                onCareTasks = { nav.navigate("caretasks") }, onMyList = { nav.navigate("mylist") }) } }
            composable("caretasks") { CareTasksScreen() }
            composable("datarequests") { DataRequestsScreen() }
            composable("audit") { AuditLogScreen() }
            composable("cleanup") { CleanupScreen() }
            composable("mylist") { MyListScreen() }
            composable("lpeople") { LeaderPeopleScreen(onOpen = { nav.navigate("lperson/$it") }) }
            composable("lperson/{id}") { e -> LeaderPersonScreen(e.arguments?.getString("id") ?: "") }
            composable("ftoday") { FamilyTodayScreen(onOpenFamily = { nav.navigate("family/$it") }, onCue = { nav.navigate("cue") }) }
            composable("families") { FamiliesScreen(onOpenFamily = { nav.navigate("family/$it") }) }
            composable("family/{id}") { e -> FamilyScreen(e.arguments?.getString("id") ?: "", isChildrensPastor = role == "children_pastor") }
            composable("cue") { ParentCueScreen(onDone = { nav.popBackStack() }) }
            composable("events") { EventsScreen(onOpenEvent = { nav.navigate("event/$it") }, onOpenPerson = { nav.navigate("person/$it") }) }
            composable("event/{id}") { e -> EventInviteScreen(e.arguments?.getString("id") ?: "", onOpenPerson = { nav.navigate("person/$it") }) }
            composable("summary") { SummaryScreen() }
            composable("rings") { RingsScreen(onOpenPerson = if (staff) null else { id -> nav.navigate("person/$id") },
                onVibe = { nav.navigate("vibe") }, onNetwork = { nav.navigate("network") }) }
            composable("network") { NetworkScreen(onOpenPerson = if (staff) null else { id -> nav.navigate("person/$id") }) }
            composable("vibe") { VibeScreen(onDone = { nav.popBackStack() }) }
            composable("levels") { CareLevelsScreen(onOpenPerson = if (staff) null else { id -> nav.navigate("person/$id") }) }
            composable("people") { ProvideNavScope(this) { PeopleScreen(onOpenPerson = { nav.navigate("person/$it") }) } }
            composable("prayer") { PrayerScreen(onOpenPerson = { nav.navigate("person/$it") }) }
            composable("setup") { SetupScreen(isStaff = staff || family || leader, isFamily = family, isAdmin = role == "admin",
                onAdmin = if (role == "admin") { r -> nav.navigate(r) } else null,
                onReplay = { firstLoad = false; orientLoad++ }, onSignOut = {
                scope.launch {
                    // Signing out wipes the phone copy. Nothing pastoral stays on a signed-out device.
                    withContext(Dispatchers.IO) {
                        app.db.clearAllTables()
                        coil.Coil.imageLoader(app).let { it.diskCache?.clear(); it.memoryCache?.clear() }   // cached photos too
                    }
                    app.supabase.auth.signOut()
                }
            }) }
            composable("checkin") { CheckinScreen(onNote = { nav.navigate("note?source=app&person=$it") }) }
            composable("share") { ShareScreen(onDone = { nav.popBackStack() }) }
            composable("batches") { BatchesScreen(onOpen = { nav.navigate("batch/$it") }) }
            composable("batch/{id}") { e -> BatchScreen(e.arguments?.getString("id") ?: "") }
            composable("promises") { PromisesScreen(onOpenPerson = { nav.navigate("person/$it") }) }
            composable("person/{id}") { e -> ProvideNavScope(this) { PersonScreen(e.arguments?.getString("id") ?: "", onNote = { nav.navigate("note?source=app&person=$it") },
                onOpenPerson = { nav.navigate("person/$it") }) } }
            composable("note?source={source}&person={person}",
                arguments = listOf(navArgument("source") { defaultValue = "app" }, navArgument("person") { nullable = true; defaultValue = null })) { e ->
                QuickNoteScreen(e.arguments?.getString("person"), e.arguments?.getString("source") ?: "app", onDone = { nav.popBackStack() })
            }
        }
        } }
    }
}
