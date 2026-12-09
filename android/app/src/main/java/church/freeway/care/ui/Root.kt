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
import androidx.compose.runtime.Composable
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

@Composable
fun FreewayCareRoot(onUnlock: () -> Unit) {
    val app = LocalContext.current.app
    val status by app.supabase.auth.sessionStatus.collectAsState()
    val locked by AppLock.locked.collectAsState()
    MaterialTheme {
        when (status) {
            is SessionStatus.Initializing -> Centered { CircularProgressIndicator() }
            is SessionStatus.Authenticated -> if (locked) LockScreen(onUnlock) else HomeScreen()
            else -> LoginScreen()
        }
    }
}

@Composable
private fun Centered(content: @Composable () -> Unit) =
    Column(Modifier.fillMaxSize().padding(24.dp), verticalArrangement = Arrangement.Center,
        horizontalAlignment = Alignment.CenterHorizontally) { content() }

@Composable
fun LoginScreen() {
    val app = LocalContext.current.app
    val scope = rememberCoroutineScope()
    var email by rememberSaveable { mutableStateOf("") }
    var password by remember { mutableStateOf("") }   // not saveable: never written to the saved-state bundle
    var error by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    Centered {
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
    }
}

@Composable
fun LockScreen(onUnlock: () -> Unit) {
    LaunchedEffect(Unit) { onUnlock() }
    Centered {
        Text("Locked", style = MaterialTheme.typography.headlineMedium)
        Button(onClick = onUnlock, modifier = Modifier.padding(top = 16.dp)) { Text("Unlock") }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun HomeScreen() {
    val app = LocalContext.current.app
    val scope = rememberCoroutineScope()
    var tab by rememberSaveable { mutableStateOf(0) }
    LaunchedEffect(Unit) { SyncScheduler.syncNow(app) }
    Scaffold(
        topBar = {
            TopAppBar(title = { Text(if (tab == 0) "Today" else "People") }, actions = {
                TextButton(onClick = {
                    scope.launch {
                        // Signing out wipes the phone copy. Nothing pastoral stays on a signed-out device.
                        withContext(Dispatchers.IO) { app.db.clearAllTables() }
                        app.supabase.auth.signOut()
                    }
                }) { Text("Sign out") }
            })
        },
        bottomBar = {
            NavigationBar {
                NavigationBarItem(selected = tab == 0, onClick = { tab = 0 }, icon = {}, label = { Text("Today") })
                NavigationBarItem(selected = tab == 1, onClick = { tab = 1 }, icon = {}, label = { Text("People") })
            }
        },
    ) { pad ->
        Column(Modifier.padding(pad)) { if (tab == 0) TodayTab() else PeopleTab() }
    }
}

@Composable
private fun TodayTab() = Centered {
    Text("Today's list arrives in step 6.", style = MaterialTheme.typography.bodyLarge)
}

@Composable
private fun PeopleTab() {
    val app = LocalContext.current.app
    val people by app.db.people().observeAll().collectAsState(initial = emptyList())
    if (people.isEmpty()) return Centered { Text("No one synced yet. Pull happens on open and every 6 hours.") }
    LazyColumn {
        items(people, key = { it.id }) { p ->
            ListItem(headlineContent = { Text(p.displayName) }, supportingContent = { Text(p.status) },
                modifier = Modifier.clickable { /* person page: step 6 */ })
            HorizontalDivider()
        }
    }
}
