package catalog

import (
	"slices"
	"testing"
)

const gb = int64(1) << 30

func pocketTotal(t *testing.T, c *Catalog, sel Selection) int64 {
	t.Helper()
	ids, err := c.Resolve(sel)
	if err != nil {
		t.Fatalf("Pocket made a selection that does not resolve: %v", err)
	}
	return c.TotalSize(ids)
}

func TestPocketStopsAtHalf(t *testing.T) {
	c, _ := ParseSigned(Embedded, EmbeddedSig, key(t))
	for _, free := range []int64{10 * gb, 30 * gb, 200 * gb} {
		sel := Pocket(c, free, 8<<30)
		if total := pocketTotal(t, c, sel); total > free/2 {
			t.Fatalf("with %d GB free the selection is %d bytes, over half", free/gb, total)
		}
		// The map's fonts and world overview come first: the map works at once.
		for _, it := range c.Items {
			if (it.Kind == KindMapAssets || it.Kind == KindMapWorld) && !slices.Contains(sel.Extra, it.ID) {
				t.Fatalf("with %d GB free the selection lacks %s", free/gb, it.ID)
			}
		}
	}
	// The first subject's essentials fit in half of 10 GB, so they are chosen.
	sel := Pocket(c, 10*gb, 8<<30)
	var first *Category
	for i := range c.Categories {
		if c.Categories[i].Kind == "tiered" {
			first = &c.Categories[i]
			break
		}
	}
	if c.TotalSize(first.Tiers["essential"]) < 4*gb && sel.Tiers[first.ID] != "essential" {
		t.Fatalf("the first subject (%s) was left out: %v", first.ID, sel.Tiers)
	}
	// With room for everything essential, every subject is chosen.
	sel = Pocket(c, 200*gb, 8<<30)
	for _, cat := range c.Categories {
		if cat.Kind == "tiered" && sel.Tiers[cat.ID] != "essential" {
			t.Fatalf("with 200 GB free, %s was left out", cat.ID)
		}
	}
	if sel.Wikipedia == "" || sel.Wikipedia == "none" {
		t.Fatal("with 200 GB free, no Wikipedia was chosen")
	}
}

func TestPocketOnATinyDevice(t *testing.T) {
	c, _ := ParseSigned(Embedded, EmbeddedSig, key(t))
	sel := Pocket(c, 1*gb, 8<<30)
	if total := pocketTotal(t, c, sel); total > gb/2 {
		t.Fatalf("with 1 GB free the selection is %d bytes", total)
	}
	if len(sel.Extra) == 0 {
		t.Fatal("with 1 GB free not even the world map was chosen")
	}
	// No space at all: an empty selection, not a panic.
	sel = Pocket(c, 0, 0)
	if total := pocketTotal(t, c, sel); total != 0 {
		t.Fatalf("with nothing free the selection is %d bytes", total)
	}
}

// On a device that runs models from their files (memory-mapped), what a
// model needs is about its file plus room for the context: measured on an
// iPhone 17 Pro Max, every model up to 2.5 GB took 1.1 to 1.3 GB of the
// 6.4 GB the app is allowed. So a phone is offered the best-tested model.
func TestPocketPicksAModelThatFits(t *testing.T) {
	c, _ := ParseSigned(Embedded, EmbeddedSig, key(t))
	phone := uint64(6_442_000_000) // what that iPhone gives the app
	sel := Pocket(c, 200*gb, phone)
	if len(sel.Models) != 1 {
		t.Fatalf("on the phone: models %v, want one", sel.Models)
	}
	got := c.Item(sel.Models[0])
	for _, it := range c.Items {
		if it.Kind == KindModel && it.File != "" && it.Rank > 0 && it.Rank < got.Rank && FitsDevice(&it, phone) {
			t.Fatalf("%s (rank %d) fits and tested better than %s (rank %d)", it.ID, it.Rank, got.ID, got.Rank)
		}
	}
	if got.Rank != 1 {
		t.Fatalf("the phone was offered %s (rank %d), not the best-tested model", got.ID, got.Rank)
	}
	if sel := Pocket(c, 200*gb, 1_000_000_000); len(sel.Models) != 0 {
		t.Fatalf("with 1 GB of memory a model was chosen: %v", sel.Models)
	}
}

func TestFitsDevice(t *testing.T) {
	small := &Item{Kind: KindModel, Size: 2_490_000_000}
	big := &Item{Kind: KindModel, Size: 8_200_000_000}
	if !FitsDevice(small, 6_442_000_000) || FitsDevice(big, 6_442_000_000) {
		t.Fatal("on a phone with 6.4 GB: a 2.5 GB model should fit and an 8.2 GB one should not")
	}
	if !FitsDevice(big, 16_000_000_000) {
		t.Fatal("on a Mac with 16 GB an 8.2 GB model should fit")
	}
}

// A model the device cannot download (no file for it) is never picked.
func TestPocketSkipsModelsWithoutAFile(t *testing.T) {
	c, _ := ParseSigned(Embedded, EmbeddedSig, key(t))
	best := Pocket(c, 200*gb, 16_000_000_000).Models[0]
	for i := range c.Items {
		if c.Items[i].ID == best {
			c.Items[i].URL, c.Items[i].File, c.Items[i].SHA256 = "", "", ""
		}
	}
	sel := Pocket(c, 200*gb, 16_000_000_000)
	if len(sel.Models) != 1 || sel.Models[0] == best {
		t.Fatalf("with %s not downloadable, Pocket chose %v", best, sel.Models)
	}
}
