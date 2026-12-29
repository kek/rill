ExUnit.start(
  exclude:
    if(System.find_executable("river") && System.find_executable("foot"), do: [], else: [:river])
)
