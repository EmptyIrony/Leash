package dev.leash.personal.ui

import androidx.compose.runtime.Composable
import org.jetbrains.compose.resources.stringResource
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.app_name

/** The product name, from the shared resources (proves the resource pipeline on both targets). */
@Composable
fun leashAppName(): String = stringResource(Res.string.app_name)
