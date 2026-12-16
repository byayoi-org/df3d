extends RefCounted

# The asset reader publishes these CPU-only arrays before any skin or
# sculpture job starts. Workers only read them.
static var parts := {}
