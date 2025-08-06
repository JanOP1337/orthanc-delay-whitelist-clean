-- Map of image type (parent) → list of accepted SeriesDescriptions
local crbSequences = {
  ["DWI"]   = { "'DWI tra', 'b 1000'},
  ["SWI"]   = { "SWIp",'Ax T2* GRE'},
  ["FLAIR"] = { "FLAIR_longTR",'3D_FLAIR'}
}
-- Build a reverse lookup: SeriesDescription → image type
local seriesToParent = {}
local requiredParents = {}

for parent, descList in pairs(crbSequences) do
  requiredParents[parent] = true
  for _, desc in ipairs(descList) do
    seriesToParent[desc] = parent
  end
end

function Initialize()
  print('Started Lua script ...')
end

function DeleteOldStudies()
  print('Checking for old studies in Orthanc...')
  local now = os.time()
  local studies = RestApiGet('/studies')

  for _, studyId in ipairs(studies) do
    local study = RestApiGet('/studies/' .. studyId)

    local timestamp = study['LastUpdate']
    local y, m, d, h, min, s = timestamp:match("(%d+)%-(%d+)%-(%d+)T(%d+):(%d+):(%d+)")
    local lastUpdate = os.time {
      year = tonumber(y),
      month = tonumber(m),
      day = tonumber(d),
      hour = tonumber(h),
      min = tonumber(min),
      sec = tonumber(s)
    }

    if now - lastUpdate > 86400 then
      print('[Orthanc Lua] Deleting study older than 24h: ' .. studyId)
      RestApiDelete('/studies/' .. studyId)
    end
  end
end

function OnHeartBeat()
  DeleteOldStudies()
end

function OnStableStudy(studyId)
  print("Stable study received: " .. studyId)

  local seriesList = ParseJson(RestApiGet('/studies/' .. studyId .. '/series'))
  local matchedSeries = {}         -- final list of series to send
  local matchedParents = {}        -- track coverage of required parents
  local matchedSeriesMap = {}      -- to avoid duplicates

  for _, series in ipairs(seriesList) do
    local seriesId = series["ID"]
    local seriesInfo = ParseJson(RestApiGet('/series/' .. seriesId))
    local desc = seriesInfo["MainDicomTags"]["SeriesDescription"]

    if desc and seriesToParent[desc] then
      local parent = seriesToParent[desc]
      if not matchedParents[parent] then
        matchedParents[parent] = true
      end

      if not matchedSeriesMap[seriesId] then
        table.insert(matchedSeries, seriesId)
        matchedSeriesMap[seriesId] = true
        print("Matched series: " .. desc .. " (parent: " .. parent .. ")")
      end
    end
  end

  -- Check if all required image types are matched
  local allCovered = true
  for parent, _ in pairs(requiredParents) do
    if not matchedParents[parent] then
      allCovered = false
      print("Missing image type: " .. parent)
      break
    end
  end
  if allCovered and #matchedSeries > 0 then
    print("All required image types matched. Sending matched series only.")
    local result = RestApiPost('/modalities/apollo/store', DumpJson(matchedSeries))
    print("Store result: " .. result)

    -- Check if FailedInstancesCount == 0
    local status, parsedResult = pcall(ParseJson, result)
    if status and parsedResult and parsedResult["FailedInstancesCount"] == 0 then
      print("Store successful (0 failed instances). Deleting study: " .. studyId)
      local ok, deleteResult = pcall(RestApiDelete, '/studies/' .. studyId)
      if ok then
        print("Study deleted successfully.")
      else
        print("Failed to delete study: " .. tostring(deleteResult))
      end
    else
      print("Store failed or had errors. Not deleting study.")
    end
  else
    print("Study rejected: Not all required image types were matched.")
  end
end
