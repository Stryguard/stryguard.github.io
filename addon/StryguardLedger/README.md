# Stryguard Auction Ledger

Pops up a small window when one of your auctions sells, saying what it was and what it went for,
and keeps count of the gold waiting in your mailbox.

## Install

Copy this `StryguardLedger` folder into
`C:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns\` and restart the game.

## Use

- When an auction sells, the window pops up (after combat, if you're fighting) with the item and its price.
- `/ledger` (or `/ahsold`) opens and closes it. `/ledger popup off` stops it popping up.
  `/ledger clear` empties the log. `/ledger test` adds a pretend sale, its mail due in a minute, to see how it looks.
- `/ledger status` says what the ledger can see (which auction house, which events, last mailbox count).
  `/ledger trace` prints every auction notice and mailbox count to chat, for tracking down problems.
- Each sale whose mail is still on its way shows a countdown from 60:00, the hour the sale mail takes,
  and turns to **due** when it should be in your mailbox. The bottom line says when the next one comes,
  and the ledger says so in chat (with a soft chime) when a sale's gold is due. `/ledger remind off` turns the chat line off.
- Hover a sale for the item tooltip, the buyer, what you'll get in the mail and the time its mail is due.

## How it knows the price

WoW: Forever runs on the modern game engine with the modern auction house (`C_AuctionHouse`), so the ledger
uses that, and falls back to the classic auction house functions on a classic client.

The game's "A buyer has been found for your auction of ..." message only names the item, and the
sale mail takes an hour to come. So the ledger remembers your auctions when you open the Auctions
tab or post something, and shows its price the moment it sells, marked with `~`. The sale notice names the auction, so
the price is usually right; for goods sold a few at a time it counts just the ones that went. Once the mail arrives, the ledger sees it at the mailbox from its subject and gold; opening the
mail shows the exact price and buyer. Sales made while you were offline turn
up from the mail too, marked "away".

## The mailbox count

The game only lets addons read your mail at a mailbox, so the bottom of the window shows:

- **In the mailbox:** all the gold in your mail when you last had a mailbox open.
- **On its way:** sales since then whose mail hasn't been counted yet, less the 5% auction cut.
- **Waiting for you:** the two together.

The log and the count are kept for each character.
