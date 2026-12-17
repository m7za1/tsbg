--[[

this Hub is protected by ???
owner: T3chif1ed

]]--

if not getgenv().t3chif1edExecuted then
    getgenv().t3chif1edExecuted = true

    if not game:IsLoaded() then
        game.Loaded:Wait()
    end

    local games = {
        [10449761463] = "https://flowauth.net/v1/loaders/TechifiedHub.lua",
    }

    local url = games[game.PlaceId]

    if url then
        local success = pcall(function()
            loadstring(game:HttpGet(url))()
        end)

        if not success then
            getgenv().t3chif1edExecuted = nil
        end
    end
end
