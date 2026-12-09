param([string]$OutputPath = 'news.json')
$ErrorActionPreference = 'Stop'
$sources = @(
    @{ name='BBC World'; topic='politics'; url='https://feeds.bbci.co.uk/news/world/rss.xml' }
    @{ name='BBC Asia'; topic='politics'; url='https://feeds.bbci.co.uk/news/world/asia/rss.xml' }
    @{ name='Al Jazeera'; topic='politics'; url='https://www.aljazeera.com/xml/rss/all.xml' }
    @{ name='DW'; topic='politics'; url='https://rss.dw.com/rdf/rss-en-all' }
    @{ name='UN News'; topic='society'; url='https://news.un.org/feed/subscribe/en/news/all/rss.xml' }
    @{ name='The Guardian: Global Development'; topic='society'; url='https://www.theguardian.com/global-development/rss' }
    @{ name='The Guardian: Ukraine'; topic='war'; url='https://www.theguardian.com/world/ukraine/rss' }
    @{ name='The Guardian: Middle East'; topic='war'; url='https://www.theguardian.com/world/middleeast/rss' }
    @{ name='MIT Technology Review'; topic='ai'; url='https://www.technologyreview.com/topic/artificial-intelligence/feed' }
    @{ name='MIT News'; topic='ai'; url='https://news.mit.edu/rss/topic/artificial-intelligence2' }
    @{ name='Google AI'; topic='ai'; url='https://blog.google/technology/ai/rss/' }
)
function Get-Field($item, [string[]]$names) {
    foreach ($name in $names) {
        $node = $item.SelectSingleNode("./*[local-name()='$name']")
        if ($node) { return $node.InnerText.Trim() }
    }
    return ''
}
$now = [DateTimeOffset]::UtcNow
$old = if (Test-Path -LiteralPath $OutputPath) { Get-Content -LiteralPath $OutputPath -Raw | ConvertFrom-Json } else { $null }
$records = [ordered]@{}
foreach ($article in $old.articles) { $records[$article.id] = $article }
$results = foreach ($source in $sources) {
    try {
        $body = (Invoke-WebRequest -Uri $source.url -TimeoutSec 16 -UserAgent 'DiemTin/1.0 (RSS reader)').Content
        $settings = [System.Xml.XmlReaderSettings]::new()
        $settings.DtdProcessing = [System.Xml.DtdProcessing]::Ignore
        $settings.MaxCharactersInDocument = 4000000
        $reader = [System.Xml.XmlReader]::Create([IO.StringReader]::new($body), $settings)
        try {
            $xml = [System.Xml.XmlDocument]::new()
            $xml.Load($reader)
        } finally { $reader.Dispose() }
        $items = $xml.SelectNodes("//*[local-name()='item' or local-name()='entry']")
        if (!$items.Count) { throw 'Feed contains no items' }
        $count = 0
        foreach ($item in $items) {
            $title = Get-Field $item @('title')
            $link = Get-Field $item @('link')
            if (!$link) {
                $link = $item.SelectSingleNode("./*[local-name()='link' and @href and (not(@rel) or @rel='alternate')]/@href").Value
            }
            $uri = $null
            if (!$title -or ![uri]::TryCreate($link, [UriKind]::Absolute, [ref]$uri) -or $uri.Scheme -notin @('http','https')) { continue }
            $url = $uri.GetLeftPart([UriPartial]::Path)
            $id = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($url))).Substring(0,24).ToLowerInvariant()
            $date = [DateTimeOffset]::MinValue
            $rawDate = Get-Field $item @('pubDate','published','date','updated')
            $published = if ([DateTimeOffset]::TryParse($rawDate, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$date)) { $date.ToUniversalTime().ToString('o') } else { $null }
            $summary = [Net.WebUtility]::HtmlDecode(((Get-Field $item @('description','summary')) -replace '<[^>]+>', ' ')) -replace '\s+', ' '
            $topics = @($records[$id].topics) + @($source.topic)
            if ($source.topic -ne 'ai' -and $title -match '\b(war|ceasefire|airstrikes?|armed conflict|invasion|missile strikes?)\b') { $topics += 'war' }
            $records[$id] = [ordered]@{
                id=$id; title=$title; url=$uri.AbsoluteUri; source=$source.name
                topics=@($topics | Where-Object { $_ } | Sort-Object -Unique)
                published_at=$published
                discovered_at=$records[$id].discovered_at ?? $now.ToString('o')
                excerpt=$summary.Substring(0,[Math]::Min(280,$summary.Length)).Trim()
            }
            $count++
        }
        if (!$count) { throw 'Feed has no valid article links' }
        @{ name=$source.name; topic=$source.topic; feed=$source.url; status='ok'; items=$count }
    } catch {
        Write-Warning "$($source.name): $($_.Exception.Message)"
        @{ name=$source.name; topic=$source.topic; feed=$source.url; status='error'; items=0 }
    }
}
if (!($results | Where-Object status -eq 'ok')) { throw 'All feeds failed. Keeping the last snapshot.' }
$recent = @($records.Values | Where-Object {
    [DateTimeOffset]($_.published_at ?? $_.discovered_at) -ge $now.AddDays(-14)
} | Sort-Object -Property { $_.published_at ?? $_.discovered_at } -Descending | Select-Object -First 500)
@{ schema_version=1; updated_at=$now.ToString('o'); sources=@($results); articles=$recent } |
    ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $OutputPath -Encoding utf8
Write-Output "Published $($recent.Count) articles."
