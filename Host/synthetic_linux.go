// SPDX-License-Identifier: GPL-3.0-only
//go:build linux && synthetic

package main

// No access to real screens or audio in Linux CI.
func capture() []byte              { panic("real capture disabled") }
func captureDisplay(uint32) []byte { return capture() }
func play([]byte) bool             { panic("real audio disabled") }
func stopAudio()                   {}
func cableAvailable() bool         { return false }
func takeRenderPeak() int          { return -1 }
