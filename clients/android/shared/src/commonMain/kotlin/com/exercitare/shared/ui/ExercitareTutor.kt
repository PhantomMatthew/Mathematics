package com.exercitare.shared.ui

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp

@Composable
fun ExercitareTutorPage(state: AppState) {
    val question by state.tutorQuestion.collectAsState()
    var identity by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(state) { identity = state.notebookScope() }
    val currentIdentity = identity
    if (currentIdentity == null) {
        Column(Modifier.fillMaxSize().padding(20.dp)) {
            Text("正在准备本人学习空间", style = MaterialTheme.typography.titleMedium)
        }
        return
    }
    AssistedLearningWorkspace(
        state = state,
        identity = currentIdentity,
        store = remember(currentIdentity) { LearningStore(currentIdentity) },
        mistakeId = null,
        onBack = { state.navigate(Screen.Home) },
        initialQuestion = question,
    )
}
