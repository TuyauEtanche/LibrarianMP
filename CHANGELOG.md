# Changelog

## 0.3.1
- Fix a frozen duplicate avatar after a world reload: the old avatar and name tag are destroyed
  before the new ones spawn (the world key also changes when the pawn is replaced in the same world).
- Stand-in body when the pawn has no full-body mesh to copy (first-person game): an engine cylinder
  160 units tall, lowered 10 units because the sent position is the capsule center; cube, then
  sphere if the cylinder is not cooked.
- tools/ghost: local relay with a simulated second player ("Ghost") and a Python stand-in bridge
  for solo testing.

## 0.3.0
- Steam peer-to-peer is the default: friends-only lobby, join a friend who is hosting or host
  yourself, "Join game" from the Steam friends list; the host's bridge runs the room.
- Relay server becomes the automatic fallback (`"mode": "relay"` to force it).

## 0.2.1
- Name defaults to the Windows user name; install zip with UE4SS and an uninstaller.

## 0.2.0
- Real shelving: other players' books are shelved with the bookcase's `InsertBook` and taken off
  with `BookDetached`, so progress counts for everyone.
- Bridge: list of relay servers tried in order; IPv4 retry; versioned exe name (a running game
  keeps the old one locked).

## 0.1.0
- Avatars with name tags, book pick-up/put-down sync, file IPC bridge, relay server.
