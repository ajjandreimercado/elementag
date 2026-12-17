#!/usr/bin/env bash
# Packs src/ into ElemenTag.rbxlx (open it in Roblox Studio). No Rojo needed.
# With Rojo instead: `rojo serve` in this folder (see default.project.json).
set -euo pipefail
cd "$(dirname "$0")"
S=src
n=0

script() { # class name file
	n=$((n + 1))
	if grep -q ']]>' "$3"; then echo "$3 contains ]]> which breaks CDATA" >&2; exit 1; fi
	printf '<Item class="%s" referent="RBX%d"><Properties><string name="Name">%s</string><ProtectedString name="Source"><![CDATA[' "$1" "$n" "$2"
	cat "$3"
	printf ']]></ProtectedString></Properties></Item>\n'
}
open() { n=$((n + 1)); printf '<Item class="%s" referent="RBX%d"><Properties><string name="Name">%s</string></Properties>\n' "$1" "$n" "$2"; }
close() { printf '</Item>\n'; }

{
	echo '<roblox xmlns:xmime="http://www.w3.org/2005/05/xmlmime" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xsi:noNamespaceSchemaLocation="http://www.roblox.com/roblox.xsd" version="4">'
	open Workspace Workspace; close
	open ReplicatedStorage ReplicatedStorage
		open Folder Shared
			script ModuleScript Config $S/ReplicatedStorage/Shared/Config.luau
		close
	close
	open ServerScriptService ServerScriptService
		script Script Main $S/ServerScriptService/Main.server.luau
		open Folder Services
			for f in $S/ServerScriptService/Services/*.luau; do
				script ModuleScript "$(basename "$f" .luau)" "$f"
			done
		close
	close
	open StarterPlayer StarterPlayer
		open StarterPlayerScripts StarterPlayerScripts
			script LocalScript Main $S/StarterPlayerScripts/Main.client.luau
			open Folder Controllers
				for f in $S/StarterPlayerScripts/Controllers/*.luau; do
					script ModuleScript "$(basename "$f" .luau)" "$f"
				done
			close
		close
	close
	echo '</roblox>'
} > ElemenTag.rbxlx

echo "Built $(pwd)/ElemenTag.rbxlx"
