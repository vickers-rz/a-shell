# iOS SSH server type-check target

This development-only Swift package compiles the production
`a-Shell/AShellSSHServer.swift` source against the pinned NIOSSH dependencies
and the downloaded `ios_system.xcframework`, without requiring every optional
a-Shell framework.

The source and binary framework entries are symbolic links to the canonical
files in this repository, so the type check cannot drift to a copied version.
