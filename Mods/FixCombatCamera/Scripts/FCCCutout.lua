-- Pure floor classification. No rendering calls.
local M={}
local ground={"floor","pavement","paving","walkway","sidewalk","cobblestone","stairs","staircase","landing","platform","ground","road","ramp","steps","terrain"}
function M.floor(name)
    local leaf=(name:match("[^./]+$") or name):lower():gsub("underground",""):gsub("background","")
    for _,word in ipairs(ground) do
        if leaf:find(word,1,true) then return true end
    end
    return false
end
return M
