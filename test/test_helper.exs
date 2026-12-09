# Starting the app must not reach into anybody's Real-Debrid account: the
# launch sweep deletes torrents, and a test run is not a launch.
Application.put_env(:laev, :sweep_on_boot, false)

# Nor pull the 7.5MB cross-id list off GitHub because a test drew a Watchlist.
Application.put_env(:laev, :refresh_anime_map, false)

ExUnit.start()
