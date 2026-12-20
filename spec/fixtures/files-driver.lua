local done

function ExecuteCommand(command, params)
  if command == "download" then
    C4:url():OnDone(function(_, responses, code, message)
      done = { responses = responses, code = code, message = message }
    end):DownloadFile(params.url, params.filename, params.alias)
  elseif command == "downloadResult" then
    return done
  else
    return C4[command](C4, unpack(params))
  end
end
