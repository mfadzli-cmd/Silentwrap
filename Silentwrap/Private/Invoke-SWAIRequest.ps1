function Invoke-SWAIHttp {
    <#
    .SYNOPSIS
    Sends one JSON request to an AI provider and returns the parsed JSON answer.

    .DESCRIPTION
    The one place Silentwrap talks to an AI provider, so tests can replace
    it. The body is sent as UTF-8 and the answer is read as UTF-8, also in
    Windows PowerShell 5.1. An HTTP error becomes an exception with the
    provider's error message; the key is never part of it.

    .PARAMETER Uri
    The provider's endpoint.

    .PARAMETER Headers
    The request headers, including the key.

    .PARAMETER Body
    The request, which is converted to JSON.

    .PARAMETER TimeoutSeconds
    How long to wait for the answer.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Uri,

        [Parameter(Mandatory)]
        [hashtable]$Headers,

        [Parameter(Mandatory)]
        [object]$Body,

        [int]$TimeoutSeconds = 600
    )

    if ($PSVersionTable.PSEdition -eq 'Desktop') {
        [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
    }
    $json = $Body | ConvertTo-Json -Depth 20 -Compress
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
    try {
        $response = Invoke-WebRequest -Uri $Uri -Method Post -Headers $Headers -Body $bytes -ContentType 'application/json; charset=utf-8' -TimeoutSec $TimeoutSeconds -UseBasicParsing -ErrorAction Stop
    }
    catch {
        $status = ''
        $detail = $_.Exception.Message
        $errorResponse = $null
        if ($_.Exception.PSObject.Properties['Response']) {
            $errorResponse = $_.Exception.Response
        }
        if ($null -ne $errorResponse) {
            try {
                $status = [int]$errorResponse.StatusCode
            }
            catch {
                $status = ''
            }
        }
        if ($_.ErrorDetails -and $_.ErrorDetails.Message) {
            $detail = $_.ErrorDetails.Message
        }
        try {
            $parsed = $detail | ConvertFrom-Json -ErrorAction Stop
            $message = Get-SWPropertyValue $parsed 'error.message'
            if ($message) {
                $detail = $message
            }
        }
        catch {
            Write-Verbose 'The error answer was not JSON.'
        }
        $hint = ''
        switch ($status) {
            401 { $hint = ' Check the API key.' }
            403 { $hint = ' The key may not have access to this model or feature.' }
            404 { $hint = ' Check the model (or Azure deployment) name and the endpoint.' }
            429 { $hint = ' The provider is rate limiting or the account is out of credit. Try again later.' }
        }
        throw ('The AI provider answered with an error{0}: {1}{2}' -f $(if ($status) { " (HTTP $status)" } else { '' }), $detail, $hint)
    }

    $stream = $response.RawContentStream
    $text = [System.Text.Encoding]::UTF8.GetString($stream.ToArray())
    return ($text | ConvertFrom-Json)
}

function Invoke-SWAIRequest {
    <#
    .SYNOPSIS
    Asks the configured AI provider one question and returns its text answer and sources.

    .DESCRIPTION
    Anthropic uses the Messages API, with the web search tool when web
    search is on. OpenAI and Azure OpenAI use the Responses API, with the
    web_search tool when web search is on. Google Gemini uses
    generateContent, with Grounding with Google Search when web search is on. The answer is the model's final
    text; Sources are the URLs the provider cited or searched.

    .PARAMETER Configuration
    Provider, Model, Endpoint and WebSearch, as Get-SWAIConfiguration returns them.

    .PARAMETER Key
    The API key.

    .PARAMETER System
    The instructions (the Silentwrap skill).

    .PARAMETER Prompt
    The question.

    .PARAMETER MaxTokens
    The longest answer, in tokens.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object]$Configuration,

        [Parameter(Mandatory)]
        [string]$Key,

        [Parameter(Mandatory)]
        [string]$System,

        [Parameter(Mandatory)]
        [string]$Prompt,

        [int]$MaxTokens = 16000
    )

    $provider = [string]$Configuration.Provider
    $model = [string]$Configuration.Model
    $sources = New-Object -TypeName System.Collections.Generic.List[string]
    $addSource = {
        param($Url)
        if ($Url -and $Url -match '^https?://' -and -not $sources.Contains([string]$Url)) {
            $sources.Add([string]$Url)
        }
    }

    try {
        if ($provider -eq 'Anthropic') {
            $headers = @{
                'x-api-key'         = $Key
                'anthropic-version' = '2026-10-21'
            }
            $messages = New-Object -TypeName System.Collections.ArrayList
            [void]$messages.Add(@{ role = 'user'; content = $Prompt })
            $body = [ordered]@{
                model         = $model
                max_tokens    = $MaxTokens
                system        = $System
                output_config = @{ effort = 'medium' }
                messages      = $messages
            }
            if ($Configuration.WebSearch) {
                $body.tools = @(@{ type = 'web_search_20260318'; name = 'web_search'; max_uses = 8 })
            }
            # A safety classifier can decline a request on these models; the
            # API then retries it on a suitable fallback model in the same call.
            if ($model -match '^claude-(opus-5-5|opus-5|fable-5|sonnet-5-5)') {
                $headers['anthropic-beta'] = 'server-side-fallback-2026-07-01'
                $body.fallbacks = 'default'
            }

            $answer = $null
            for ($attempt = 0; $attempt -lt 6; $attempt++) {
                $answer = Invoke-SWAIHttp -Uri 'https://api.anthropic.com/v1/messages' -Headers $headers -Body $body
                if ($answer.stop_reason -ne 'pause_turn') {
                    break
                }
                # The server-side search loop paused: send its answer back to resume.
                [void]$messages.Add(@{ role = 'assistant'; content = $answer.content })
                $container = Get-SWPropertyValue $answer 'container.id'
                if ($container) {
                    $body.container = $container
                }
            }
            if ($answer.stop_reason -eq 'refusal') {
                throw 'The AI model declined to answer this request.'
            }
            if ($answer.stop_reason -eq 'pause_turn') {
                throw 'The AI research did not finish. Try again, or turn web search off.'
            }
            $text = ''
            foreach ($block in @($answer.content)) {
                if ($block.type -eq 'text') {
                    $text += [string]$block.text
                    foreach ($citation in @(Get-SWPropertyValue $block 'citations' | Where-Object { $_ })) {
                        & $addSource (Get-SWPropertyValue $citation 'url')
                    }
                }
            }
            $usedModel = [string]$answer.model
        }
        elseif ($provider -eq 'Gemini') {
            if ($model -notmatch '^[A-Za-z0-9._-]+$') {
                throw "The Gemini model name '$model' is not valid. Use a model code such as gemini-4-argon."
            }
            $headers = @{ 'x-goog-api-key' = $Key }
            $body = [ordered]@{
                systemInstruction = @{ parts = @(@{ text = $System }) }
                contents          = @(@{ role = 'user'; parts = @(@{ text = $Prompt }) })
                generationConfig  = @{ maxOutputTokens = $MaxTokens }
            }
            if ($Configuration.WebSearch) {
                $body.tools = @(@{ google_search = @{} })
            }
            $uri = 'https://generativelanguage.googleapis.com/v1beta/models/{0}:generateContent' -f $model
            $answer = Invoke-SWAIHttp -Uri $uri -Headers $headers -Body $body
            $blocked = Get-SWPropertyValue $answer 'promptFeedback.blockReason'
            if ($blocked) {
                throw "The AI model declined to answer this request ($blocked)."
            }
            $candidate = @($answer.candidates | Where-Object { $_ })[0]
            if ($null -eq $candidate) {
                throw 'The AI provider returned no answer.'
            }
            $finish = [string](Get-SWPropertyValue $candidate 'finishReason')
            if ($finish -in @('SAFETY', 'RECITATION', 'BLOCKLIST', 'PROHIBITED_CONTENT', 'SPII')) {
                throw "The AI model declined to answer this request ($finish)."
            }
            $text = ''
            foreach ($part in @(Get-SWPropertyValue $candidate 'content.parts' | Where-Object { $_ })) {
                # Thought summaries are not part of the answer.
                if (-not (Get-SWPropertyValue $part 'thought')) {
                    $text += [string](Get-SWPropertyValue $part 'text')
                }
            }
            if ($finish -eq 'MAX_TOKENS' -and -not $text.Trim()) {
                throw 'The AI answer was not complete (max tokens).'
            }
            foreach ($chunk in @(Get-SWPropertyValue $candidate 'groundingMetadata.groundingChunks' | Where-Object { $_ })) {
                & $addSource (Get-SWPropertyValue $chunk 'web.uri')
            }
            $usedModel = [string](Get-SWPropertyValue $answer 'modelVersion')
        }
        else {
            if ($provider -eq 'AzureOpenAI') {
                $endpoint = ([string]$Configuration.Endpoint).Trim().TrimEnd('/')
                if ($endpoint -notmatch '^https://') {
                    throw 'Azure OpenAI needs the endpoint of your resource, for example https://contoso.openai.azure.com.'
                }
                if ($endpoint -notmatch '/openai/v1$') {
                    $endpoint = $endpoint -replace '/openai(/v1)?$', ''
                    $endpoint += '/openai/v1'
                }
                $uri = $endpoint + '/responses'
                $headers = @{ 'api-key' = $Key }
            }
            else {
                $uri = 'https://api.openai.com/v1/responses'
                $headers = @{ 'Authorization' = 'Bearer ' + $Key }
            }
            $body = [ordered]@{
                model        = $model
                instructions = $System
                input        = $Prompt
            }
            if ($Configuration.WebSearch) {
                $body.tools = @(@{ type = 'web_search' })
            }
            $answer = Invoke-SWAIHttp -Uri $uri -Headers $headers -Body $body
            if ($answer.status -and $answer.status -ne 'completed') {
                $reason = Get-SWPropertyValue $answer 'incomplete_details.reason'
                throw ('The AI answer was not complete ({0}).' -f $(if ($reason) { $reason } else { $answer.status }))
            }
            $text = ''
            foreach ($item in @($answer.output)) {
                if ($item.type -eq 'message') {
                    foreach ($part in @($item.content)) {
                        if ($part.type -eq 'output_text') {
                            $text += [string]$part.text
                            foreach ($annotation in @(Get-SWPropertyValue $part 'annotations' | Where-Object { $_ })) {
                                & $addSource (Get-SWPropertyValue $annotation 'url')
                            }
                        }
                        elseif ($part.type -eq 'refusal') {
                            throw 'The AI model declined to answer this request.'
                        }
                    }
                }
            }
            $usedModel = [string]$answer.model
        }
    }
    catch {
        # Never let the key reach an error message.
        throw (Hide-SWSecret -Text $_.Exception.Message -Secret $Key)
    }

    if (-not $text.Trim()) {
        throw 'The AI provider returned no text.'
    }
    if (-not $usedModel) {
        $usedModel = $model
    }
    return [pscustomobject]@{
        Text    = $text
        Sources = $sources.ToArray()
        Model   = $usedModel
    }
}

function ConvertFrom-SWAIAnswer {
    <#
    .SYNOPSIS
    Reads the JSON object at the end of an AI answer.

    .DESCRIPTION
    Takes the last ```json code block, or else the last {...} in the text,
    and parses it. Returns $null when there is no valid JSON object.

    .PARAMETER Text
    The model's answer.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Text
    )

    $candidates = New-Object -TypeName System.Collections.Generic.List[string]
    $fences = [regex]::Matches($Text, '```(?:json)?\s*(\{[\s\S]*?\})\s*```')
    for ($index = $fences.Count - 1; $index -ge 0; $index--) {
        $candidates.Add($fences[$index].Groups[1].Value)
    }
    $first = $Text.IndexOf('{')
    $last = $Text.LastIndexOf('}')
    if ($first -ge 0 -and $last -gt $first) {
        $candidates.Add($Text.Substring($first, $last - $first + 1))
    }
    foreach ($candidate in $candidates) {
        try {
            $parsed = $candidate | ConvertFrom-Json -ErrorAction Stop
            if ($parsed -is [psobject] -and $parsed.PSObject.Properties['installArguments']) {
                return $parsed
            }
        }
        catch {
            Write-Verbose 'A JSON candidate in the AI answer did not parse.'
        }
    }
    return $null
}
