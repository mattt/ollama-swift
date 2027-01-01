# Ollama Swift Client

A Swift client library for interacting with the
[Ollama API](https://docs.ollama.com/api).

## Requirements

- Swift 6.0+
- macOS 13+, iOS 16+, Mac Catalyst 16+, tvOS 16+, watchOS 9+, or visionOS 1+
- [Ollama](https://ollama.com), tested with v0.40.26

## Installation

### Swift Package Manager

Add the following to your `Package.swift` file:

```swift
.package(url: "https://github.com/mattt/ollama-swift.git", from: "2.0.0")
```

To update from version 1, see [Migrating to 2.0](#migrating-to-20).

## Usage

> [!NOTE]
> Most of the example code for this library uses the
> [qwen3.5:4b](https://ollama.com/library/qwen3.5:4b) model.
> Run the following command to download the model to run these examples yourself:
>
> ```
> ollama pull qwen3.5:4b
> ```
>
> By default, this model thinks before it answers.
> Some examples set `think` to `false` to get the answer sooner.
> See [Using Thinking Models](#using-thinking-models).

### Initializing the client

```swift
import Foundation
import Ollama

// Use the default client (http://localhost:11434)
let client = Client.default

// Or create a custom client
let customClient = Client(host: URL(string: "http://your-ollama-host:11434")!, userAgent: "MyApp/1.0")
```

The client appends the path of each endpoint to the host,
so a server behind a proxy can have a base path, such as `https://example.com/ollama`.
Do not include `/api`.

#### Using Ollama's cloud

A local server that is signed in to Ollama can run
[cloud models](https://docs.ollama.com/cloud).
Use the cloud name of the model, such as `gemma4:cloud`.
To send requests directly to `ollama.com`,
add an [API key](https://ollama.com/settings/keys) to the headers of the client:

```swift
let cloud = Client(
    host: URL(string: "https://ollama.com")!,
    headers: ["Authorization": "Bearer \(apiKey)"]
)

let response = try await cloud.chat(
    model: "gpt-oss:120b",
    messages: [.user("Why is the sky blue?")]
)
print(response.message.content)
```

The client sends these headers only to its host.
If a server redirects a request to a different scheme, host, or port, the client removes the headers.
If you use your own `URLSession`, do not put a key in its `httpAdditionalHeaders`,
because `URLSession` sends them to each address.
The text of an error from the client does not repeat a key from these headers.
The client finds a key by the end of the name of its header or cookie,
such as `Authorization`, `X-API-Key`, or `session`.
The key is then the complete value, or the text after the name of a scheme, such as `Bearer`.
In other headers and cookies, a key is a text of 16 or more characters
that has letters and digits, but no separator, such as a space or a colon.
Headers that describe a request, such as `Accept` and `User-Agent`, have no keys.
The properties `response` and `signInURL` of an error contain what the server sent.

The same client can search the web and read web pages:

```swift
let search = try await cloud.webSearch("What is new in Swift?", maxResults: 3)
for result in search.results {
    print("\(result.title): \(result.url)")
}

let page = try await cloud.webFetch("https://www.swift.org")
print(page.content)
```

### Handling errors

If the server reports an error, the client throws a `Client.Error`
that has the message and the HTTP status of the server:

```swift
do {
    let response = try await client.generate(model: "qwen3.5:4b", prompt: "Hello!")
    print(response.response)
} catch let error as Client.Error where error.statusCode == 404 {
    print("Pull the model first: \(error.message)")
} catch let error as Client.Error where error.statusCode == 401 {
    // The server can give the address where the user signs in
    print("Sign in to Ollama: \(error.signInURL?.absoluteString ?? error.message)")
} catch {
    // For example, a `URLError` if the server is not running
    print("Error: \(error)")
}
```

Use the `code` of the error to find its kind, such as `.serverError` or `.decodingFailed`.

### Generating text

Generate text using a specified model:

```swift
do {
    let response = try await client.generate(
        model: "qwen3.5:4b",
        prompt: "Tell me a joke about Swift programming.",
        options: [
            "temperature": 0.7,
            "num_predict": 100
        ],
        think: false,  // Thinking also counts toward `num_predict`
        keepAlive: .minutes(10)  // Keep model loaded for 10 minutes
    )
    print(response.response)
} catch {
    print("Error: \(error)")
}
```

#### Streaming text generation

Generate text in a streaming fashion to receive responses in real-time:

```swift
do {
    let stream = client.generateStream(
        model: "qwen3.5:4b",
        prompt: "Tell me a joke about Swift programming.",
        options: [
            "temperature": 0.7,
            "num_predict": 100
        ],
        think: false
    )

    var fullResponse = ""
    for try await chunk in stream {
        // Process each chunk of the response as it arrives
        print(chunk.response, terminator: "")
        fullResponse += chunk.response
    }
    print("\nFull response: \(fullResponse)")
} catch {
    print("Error: \(error)")
}
```

To stop a response early, leave the loop with `break`.
The client then closes the connection, and the server stops its work.
You can read a stream only one time.

If the server closes the connection before the last chunk,
the stream throws a `Client.Error` with the code `.incompleteStream`.
If the connection fails, the stream throws a `URLError`.
If you cancel the task that reads the stream, the stream throws a `CancellationError`.

#### Setting more options

The function `generate(model:prompt:)` has parameters for common options.
To use all options, create a request:

```swift
var request = Client.GenerateRequest(
    model: "qwen2.5-coder:1.5b",
    prompt: "func add(_ a: Int, _ b: Int) -> Int {"
)
request.suffix = "}"  // The model writes the text between the prompt and the suffix
request.options = ["temperature": 0]
request.logprobs = true
request.topLogprobs = 3

let response = try await client.generate(request)
print(response.response)

for token in response.logprobs ?? [] {
    print("\(token.token): \(exp(token.logprob).formatted(.percent))")
}
```

Only some models accept a suffix, such as qwen2.5-coder.
The property `capabilities` of `showModel(_:)` contains `.insert` for such a model.

Chats, embeddings, and other functions also have a request type,
such as `Client.ChatRequest`.

### Chatting with a model

Generate a chat completion:

```swift
do {
    let response = try await client.chat(
        model: "qwen3.5:4b",
        messages: [
            .system("You are a helpful assistant."),
            .user("In which city is Apple Inc. located?")
        ],
        think: false,
        keepAlive: .minutes(10)  // Keep model loaded for 10 minutes
    )
    print(response.message.content)
} catch {
    print("Error: \(error)")
}
```

#### Streaming chat responses

Stream chat responses to get real-time partial completions:

```swift
do {
    let stream = client.chatStream(
        model: "qwen3.5:4b",
        messages: [
            .system("You are a helpful assistant."),
            .user("Write a short poem about Swift programming.")
        ],
        think: false
    )

    var fullContent = ""
    for try await chunk in stream {
        // Process each chunk of the message as it arrives
        print(chunk.message.content, terminator: "")
        fullContent += chunk.message.content
    }
    print("\nComplete poem: \(fullContent)")
} catch {
    print("Error: \(error)")
}
```

You can also stream chat responses when using tools:

```swift
do {
    let stream = client.chatStream(
        model: "qwen3.5:4b",
        messages: [
            .system("You are a helpful assistant that can check the weather."),
            .user("What's the weather like in Portland?")
        ],
        tools: [weatherTool]
    )

    for try await chunk in stream {
        // Check if the model is making tool calls
        if let toolCalls = chunk.message.toolCalls, !toolCalls.isEmpty {
            print("Model is requesting tool: \(toolCalls[0].function.name)")
        }

        // Print content from the message as it streams
        print(chunk.message.content, terminator: "")

        // Check if this is the final chunk
        if chunk.done {
            print("\nResponse complete")
        }
    }
} catch {
    print("Error: \(error)")
}
```

#### Sending images

Add images to a message for a [model with vision](https://ollama.com/search?c=vision):

```swift
let image = try Data(contentsOf: URL(fileURLWithPath: "photo.jpg"))

let response = try await client.chat(
    model: "qwen3.5:4b",
    messages: [.user("What is in this picture?", images: [image])]
)
print(response.message.content)
```

### Using Structured Outputs

You can request structured outputs from models by specifying a format.
Pass `"json"` to get back a JSON string,
or specify a full [JSON Schema](https://json-schema.org):

```swift
// Simple JSON format
let response = try await client.chat(
    model: "qwen3.5:4b",
    messages: [.user("List 3 colors.")],
    format: "json",
    think: false
)
```

```swift
// Using JSON schema for more control
let schema: Value = [
    "type": "object",
    "properties": [
        "colors": [
            "type": "array",
            "items": [
                "type": "object",
                "properties": [
                    "name": ["type": "string"],
                    "hex": ["type": "string"]
                ],
                "required": ["name", "hex"]
            ]
        ]
    ],
    "required": ["colors"]
]

let response = try await client.chat(
    model: "qwen3.5:4b",
    messages: [.user("List 3 colors with their hex codes.")],
    format: schema,
    think: false
)

// The response will be a JSON object matching the schema:
// {
//   "colors": [
//     {"name": "papayawhip", "hex": "#FFEFD5"},
//     {"name": "indigo", "hex": "#4B0082"},
//     {"name": "navy", "hex": "#000080"}
//   ]
// }
```

Many models generate the properties in the order of the schema,
so you can put a property with the reasons before the property with the answer.
In a chat, a model that uses the template of its GGUF file generates them in alphabetical order.
For such a model, the property `templateSource` of `showModel(_:)` is `gguf_chat_template`.
The format parameter works with both `chat` and `generate` methods.

### Using Thinking Models

Some models support a "thinking" mode
where they show their reasoning process before providing the final answer.
This is particularly useful for complex reasoning tasks.

```swift
// Generate with thinking enabled
let response = try await client.generate(
    model: "qwen3.5:4b",
    prompt: "What is 17 * 23? Show your work.",
    think: true
)

print("Thinking: \(response.thinking ?? "None")")
print("Answer: \(response.response)")
```

You can also use thinking in chat conversations:

```swift
let response = try await client.chat(
    model: "qwen3.5:4b",
    messages: [
        .system("You are a helpful mathematician."),
        .user("Calculate 9.9 + 9.11 and explain your reasoning.")
    ],
    think: true
)

print("Thinking: \(response.message.thinking ?? "None")")
print("Response: \(response.message.content)")
```

If you do not set `think`, the server uses the default of the model, which can be to think.
Some models have levels of thinking:

```swift
let response = try await client.chat(
    model: "gpt-oss:20b",
    messages: [.user("How many letters \"r\" are in \"strawberry\"?")],
    think: .high  // Or `.low` or `.medium`
)
print(response.message.content)
```

Other models can have other levels.
For a level that has no constant, use a string, such as `think: "xhigh"`.
You can check which models support thinking, and with which values:

```swift
let modelInfo = try await client.showModel("gpt-oss:20b")
if modelInfo.capabilities.contains(.thinking) {
    print("🧠 This model supports thinking!")
}
if let thinking = modelInfo.thinking {
    print("Values: \(thinking.values), default: \(thinking.default)")
}
```

### Managing Model Memory with Keep-Alive

You can control how long a model stays loaded in memory using the `keepAlive` parameter.
This is useful for managing memory usage and response times.

```swift
// Keep the model loaded for 10 minutes
let response = try await client.generate(
    model: "qwen3.5:4b",
    prompt: "Hello!",
    keepAlive: .minutes(10)
)

// Unload the model immediately after the response
let lastResponse = try await client.generate(
    model: "qwen3.5:4b",
    prompt: "Goodbye!",
    keepAlive: .none
)
```

- **`.default`** - Use the server's default keep-alive behavior (default if not specified)
- **`.none`** - Unload immediately after the request
- **`.seconds(Int)`** - Keep loaded for the specified number of seconds
- **`.minutes(Int)`** - Keep loaded for the specified number of minutes
- **`.hours(Int)`** - Keep loaded for the specified number of hours
- **`.duration(Duration)`** - Keep loaded for the specified duration
- **`.forever`** - Keep loaded indefinitely

> [!NOTE]
> Zero durations (e.g., `.seconds(0)`) are treated as `.none` (unload immediately).
> Negative durations are treated as `.forever` (keep loaded indefinitely).

### Using Tools

Ollama supports tool calling with models,
allowing models to perform complex tasks or interact with external services.

> [!NOTE]
> Tool support requires a [compatible model](https://ollama.com/search?c=tools),
> such as qwen3.5.

#### Creating a Tool

Define a tool by specifying its name, description, parameters, and implementation:

```swift
struct WeatherInput: Codable {
    let city: String
}

struct WeatherOutput: Codable {
    let temperature: Double
    let conditions: String
}

let weatherTool = Tool<WeatherInput, WeatherOutput>(
    name: "get_current_weather",
    description: """
    Get the current weather for a city,
    with conditions ("sunny", "cloudy", etc.)
    and temperature in °C.
    """,
    parameters: [
        "city": [
            "type": "string",
            "description": "The city to get weather for"
        ]
    ],
    required: ["city"]
) { input async throws -> WeatherOutput in
    // Implement weather lookup logic here
    return WeatherOutput(temperature: 18.5, conditions: "cloudy")
}
```

The `parameters` argument has the [JSON Schema](https://json-schema.org) of each parameter,
and the client keeps their order.
To use other keywords, such as `$defs`,
pass a complete schema that has `"type": "object"` and `"properties"`.

The arguments of a tool call are JSON values.
A whole number outside the range of `Int` becomes a `Double`, which has a precision of 15 to 17 digits,
so `9223372036854775809` becomes `9223372036854776000`.
For a long identifier, use a parameter with the type `string`.

#### Using Tools in Chat

Provide tools to the model during chat:

```swift
let messages: [Chat.Message] = [
    .system("You are a helpful assistant that can check the weather."),
    .user("What's the weather like in Portland?")
]

let response = try await client.chat(
    model: "qwen3.5:4b",
    messages: messages,
    tools: [weatherTool]
)

// Handle tool calls in the response
if let toolCalls = response.message.toolCalls {
    for toolCall in toolCalls {
        print("Tool called: \(toolCall.function.name)")
        print("Arguments: \(toolCall.function.arguments)")
    }
}
```

#### Multi-turn Tool Conversations

Tools can be used in multi-turn conversations,
where the model can use tool results to provide more detailed responses.
Add the message with the tool calls to the conversation, and then a result for each call:

```swift
struct HexColorInput: Codable {
    let red: Double
    let green: Double
    let blue: Double
}

let rgbToHexTool = Tool<HexColorInput, String>(
    name: "rgb_to_hex",
    description: "Converts RGB components from 0 to 1 to a hex code",
    parameters: [
        "red": ["type": "number"],
        "green": ["type": "number"],
        "blue": ["type": "number"]
    ],
    required: ["red", "green", "blue"]
) { input in
    [input.red, input.green, input.blue]
        .map { String(format: "%02X", Int(min(max($0, 0), 1) * 255)) }
        .joined()
}

enum ToolError: Error {
    case invalidParameters
}

var messages: [Chat.Message] = [
    .system("You are a helpful assistant that can convert colors."),
    .user("What's the hex code for yellow?")
]

// First turn - model calls the tool
let response1 = try await client.chat(
    model: "qwen3.5:4b",
    messages: messages,
    tools: [rgbToHexTool]
)
messages.append(response1.message)

// Add the result of each tool call to the conversation
for toolCall in response1.message.toolCalls ?? [] {
    // Parse the tool arguments
    let args = toolCall.function.arguments
    guard let red = args["red"].flatMap({ Double($0, strict: false) }),
          let green = args["green"].flatMap({ Double($0, strict: false) }),
          let blue = args["blue"].flatMap({ Double($0, strict: false) })
    else {
        throw ToolError.invalidParameters
    }

    // Execute the tool with the input
    let hexColor = try await rgbToHexTool(HexColorInput(red: red, green: green, blue: blue))

    messages.append(
        .tool(hexColor, toolName: toolCall.function.name, toolCallID: toolCall.id)
    )
}

// Second turn - model uses the tool result
let response2 = try await client.chat(
    model: "qwen3.5:4b",
    messages: messages,
    tools: [rgbToHexTool]
)
print(response2.message.content)
```

### Generating embeddings

Generate embeddings for a given text:

```swift
do {
    let response = try await client.embed(
        model: "embeddinggemma",
        input: "Here is an article about llamas..."
    )
    print("Embeddings: \(response.embeddings.rawValue)")
} catch {
    print("Error: \(error)")
}
```

Generate embeddings for multiple texts in a single batch:

```swift
do {
    let texts = [
        "First article about llamas...",
        "Second article about alpacas...",
        "Third article about vicuñas..."
    ]

    let response = try await client.embed(
        model: "embeddinggemma",
        inputs: texts
    )

    // Access embeddings for each input
    for (index, embedding) in response.embeddings.rawValue.enumerated() {
        print("Embedding \(index): \(embedding.count) dimensions")
    }
} catch {
    print("Error: \(error)")
}
```

### Deciding with System One

System One answers choice, yes/no, and scoring questions about a state
with a model trained for decisions, such as Nimble.
It requires Ollama v0.35.0 or later (v0.40.5 or later for cloud models).
For the current `nimble` model, use v0.40.4 or later.

```swift
do {
    let response = try await client.systemOne(
        model: "nimble",
        state: "Our checkout has returned 500 errors since 9am.",
        questions: [
            "label": .choice(
                instructions: "Which label fits this ticket?",
                criteria: [
                    "billing": "Payments and refunds",
                    "bug": "Software errors",
                    "account": "Login and account access"
                ]
            ),
            "refund": .noul(
                instructions: "Is the customer requesting a refund?"
            ),
            "urgency": .score(
                instructions: "How urgently does this ticket need a response?",
                criteria: [
                    "Routine: no time pressure",
                    "Soon: a customer is inconvenienced",
                    "Immediate: a critical service is unavailable"
                ]
            )
        ]
    )

    if let label = response.answers["label"]?.choice {
        print("Label: \(label.option) (confidence: \(label.confidence))")
    }
    if let refund = response.answers["refund"]?.noul {
        print("Probability of a refund request: \(refund.probability)")
    }
    if let urgency = response.answers["urgency"]?.score {
        print("Urgency: \(urgency.value) / 2")
    }
} catch {
    print("Error: \(error)")
}
```

The answers and the probabilities have the order of the request.

### Managing models

#### Listing models

List available models.
To list the models that are loaded into memory, use `listRunningModels()`.

```swift
do {
    let response = try await client.listModels()
    for model in response.models {
        print("Model: \(model.name), Modified: \(model.modifiedAt.formatted())")
    }
} catch {
    print("Error: \(error)")
}
```

#### Retrieving model information

Get detailed information about a specific model:

```swift
do {
    let modelInfo = try await client.showModel("qwen3.5:4b")
    print("Modelfile: \(modelInfo.modelfile)")
    print("Parameters: \(modelInfo.parameters ?? "None")")
    print("Template: \(modelInfo.template)")
    print("Capabilities: \(modelInfo.capabilities.map(\.rawValue))")
} catch {
    print("Error: \(error)")
}
```

#### Pulling a model

Download a model from the Ollama library:

```swift
do {
    try await client.pullModel("qwen3.5:4b")
    print("Model successfully pulled")
} catch {
    print("Error: \(error)")
}
```

Show the progress of the download:

```swift
for try await progress in client.pullModelStream("qwen3.5:4b") {
    if let fraction = progress.fractionCompleted {
        print("\(progress.status): \(fraction.formatted(.percent))")
    } else {
        print(progress.status)
    }
}
```

#### Creating a model

Create a model from another model:

```swift
try await client.createModel(
    name: "mario",
    from: "qwen3.5:4b",
    system: "You are Mario from Super Mario Bros.",
    parameters: ["temperature": 1]
)
```

Create a model from a file:

```swift
let file = URL(fileURLWithPath: "model.gguf")
let digest = try await client.uploadBlob(contentsOf: file)

var request = Client.CreateModelRequest(name: "my-model")
request.files = [file.lastPathComponent: digest]

for try await progress in client.createModelStream(request) {
    print(progress.status)
}
```

#### Pushing a model

```swift
do {
    try await client.pushModel("mynamespace/mymodel:latest")
    print("Model successfully pushed")
} catch {
    print("Error: \(error)")
}
```

#### Copying and deleting a model

```swift
try await client.copyModel(source: "qwen3.5:4b", destination: "qwen3.5-backup")
try await client.deleteModel("qwen3.5-backup")
```

## Migrating to 2.0

Version 2.0 follows Ollama v0.40.26,
and it makes room for later additions to the Ollama API.
Most calls do not change.
The compiler does not find the changes under [Changes in behavior](#changes-in-behavior),
so read that section also if your code compiles.

### Requirements

Version 2.0 requires Swift 6.0 and, for Mac Catalyst, version 16.
Your own package or app can continue to use the Swift 5 language mode.

### Model operations throw errors

`createModel`, `copyModel`, `deleteModel`, `pullModel`, and `pushModel` returned `false`
if the server gave an error status, so the message from the server was lost.
If the server gave an error after the status 200, they returned `true`.
They now throw an error in both cases.
As before, they also throw an error if the connection fails.

`copyModel` returns a `ProgressResponse`.
Its status is `success`, or a warning if the server copied only a part of the model.

`createModel`, `pullModel`, and `pushModel` now read a stream,
and they throw an error if the last status of the stream is not `success`.
If your tests have their own server, it must send `{"status":"success"}`.
Such a server must also read the name of the model from `model` instead of `name`
in the requests of `createModel`, `deleteModel`, `pullModel`, `pushModel`, and `showModel`.

```swift
// Before
if try await client.pullModel("qwen3.5:4b") {
    print("Model successfully pulled")
} else {
    print("Failed to pull model")
}

// After
do {
    try await client.pullModel("qwen3.5:4b")
    print("Model successfully pulled")
} catch {
    print("Failed to pull model: \(error)")
}
```

The function `createModel(name:modelfile:path:)` is gone,
because the server does not accept a Modelfile.
Use `createModel(name:from:)` or `createModel(_:)`.

```swift
// Before
let created = try await client.createModel(
    name: "mario",
    modelfile: """
    FROM qwen3.5:4b
    SYSTEM You are Mario from Super Mario Bros.
    """
)

// After
try await client.createModel(
    name: "mario",
    from: "qwen3.5:4b",
    system: "You are Mario from Super Mario Bros."
)
```

### `Client.Error` is a structure

An error now has a code, a message, the HTTP response, and the underlying error.
As a structure, it can get more codes and properties without a source break.

```swift
// Before
do {
    _ = try await client.version()
} catch Client.Error.responseError(let response, let detail) {
    print(response.statusCode, detail)
} catch Client.Error.decodingError(_, let detail) {
    print(detail)
}

// After
do {
    _ = try await client.version()
} catch let error as Client.Error where error.code == .serverError {
    print(error.statusCode!, error.message)
} catch let error as Client.Error where error.code == .decodingFailed {
    print(error.underlyingError!)
}
```

| Version 1 | Version 2 |
| --- | --- |
| `.requestError` | `.invalidRequest` |
| `.responseError` | `.serverError`, or `.invalidResponse` if the response is empty |
| `.decodingError` | `.decodingFailed` |
| `.unexpectedError` | `.invalidResponse` |

### Streams have their own type

`generateStream` and `chatStream` return a `Client.ResponseStream` instead of an `AsyncThrowingStream`.
An `AsyncThrowingStream` in a variable continued after `break`,
so the server continued to generate text that no one read.
Loops compile without a change. Change the type where your code names it:

```swift
// Before
func read(_ stream: AsyncThrowingStream<Client.ChatResponse, any Error>) async throws -> String {
    var content = ""
    for try await chunk in stream { content += chunk.message.content }
    return content
}

// After
func read(_ stream: Client.ResponseStream<Client.ChatResponse>) async throws -> String {
    var content = ""
    for try await chunk in stream { content += chunk.message.content }
    return content
}
```

A test can create a stream with `Client.ResponseStream { continuation in … }`,
which takes the same function as `AsyncThrowingStream`.

`chatStream` does not throw an error when you call it. The stream throws the error.
The compiler gives a warning for `try` and `await` that are not necessary.

```swift
// Before
let stream = try await client.chatStream(model: "qwen3.5:4b", messages: messages)

// After
let stream = client.chatStream(model: "qwen3.5:4b", messages: messages)
```

### Durations are `Duration` values

Ollama sends nanoseconds,
and version 1 gave this number as a `TimeInterval`, which has the unit seconds.

```swift
// Before
if let duration = response.totalDuration {
    print("\(duration / 1_000_000_000) seconds")
}

// After
if let duration = response.totalDuration {
    print("\(duration / .seconds(1)) seconds")
}
```

### Dates are `Date` values

The properties `modifiedAt` of a model and `expiresAt` of a running model were strings.
In addition, the property `model` of a running model is a `Model.ID`. Its `rawValue` is the string.

```swift
// Before
for model in try await client.listModels().models {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions.insert(.withFractionalSeconds)
    print(formatter.date(from: model.modifiedAt) ?? .distantPast)
}

// After
for model in try await client.listModels().models {
    print(model.modifiedAt)
}
```

### JSON objects keep the order of their keys

Many models read the parameters of a tool, the properties of a schema,
or the options of a System One question in the order that you send them.
Version 1 sent them in a random order, which could change the answer.
JSON objects are now `Value.Object` values.
Dictionary literals compile without a change.
Convert a dictionary in a variable:

```swift
// Before
let properties: [String: Value] = ["city": ["type": "string"]]
let schema = Value.object(["type": "object", "properties": .object(properties)])
let names = schema.objectValue.map { Array($0.keys) }

// After
let properties: Value.Object = ["city": ["type": "string"]]
let schema = Value.object(["type": "object", "properties": .object(properties)])
let names = schema.objectValue.map { Array($0.keys) }

// Or, to convert between the types
let dictionary: [String: Value] = properties.dictionary
let sorted = Value.Object(dictionary)
```

This applies to `Value.object`, to the arguments of a tool call,
and to the schema and the parameters of a `Tool`.
In System One, it applies to the questions, the criteria of a choice, a state that is an object,
the answers, the probabilities, and the legend of a score.
Convert a dictionary of questions with `OrderedObject(questions)`.

```swift
// Before
let function: [String: Value] = ["name": "echo", "parameters": ["type": "object"]]
let tool = Tool<String, String>(schema: function) { $0 }

// After
let function: [String: Value] = ["name": "echo", "parameters": ["type": "object"]]
let tool = Tool<String, String>(schema: Value.Object(function)) { $0 }
```

Two objects are equal only if their keys have the same order.
A model can write the arguments of a tool call in any order, so compare the `dictionary` of each object:

```swift
// Before
let isTokyo = call.function.arguments == ["city": "Tokyo", "unit": "celsius"]

// After
let isTokyo = call.function.arguments.dictionary == ["city": "Tokyo", "unit": "celsius"]
```

This comparison ignores the order of one object.
For an object in this object, compare the `dictionary` of that object also.

### Thinking has levels

The parameter `think` has the type `Think`, because some models have levels of thinking.
`true` and `false` compile without a change.
Convert a Boolean in a variable:

```swift
// Before
let response = try await client.chat(
    model: "qwen3.5:4b", messages: messages, think: showsThinking)

// After
let response = try await client.chat(
    model: "qwen3.5:4b", messages: messages, think: Think(showsThinking))
```

For an optional Boolean, use `showsThinking.map { Think($0) }`.

### Roles are open

`Chat.Message.Role` is a structure, because Ollama can add roles.
A `switch` over a role needs a default case, `Role(rawValue:)` does not return an optional,
and `Role.allCases` is gone.

```swift
// Before
switch message.role {
case .user: print("You")
case .assistant: print("Model")
case .system, .tool: break
}

// After
switch message.role {
case .user: print("You")
case .assistant: print("Model")
default: break
}
```

### Chats have no `template`

The server ignores a template for `/api/chat`,
so `chat` and `chatStream` do not have the parameter `template`.
To use your own template, call `generate`.

```swift
// Before
let response = try await client.chat(
    model: "qwen3.5:4b", messages: messages, template: "{{ .Prompt }}")

// After
let response = try await client.chat(model: "qwen3.5:4b", messages: messages)
```

### System One questions and answers are structures

Ollama can add types of questions, and it can add values to an answer.
You create a question as before, such as `.noul(instructions:)`.
To read one, use its properties `type`, `choiceCriteria`, `noulCriteria`, and `scoreCriteria`.
Read an answer from the property for its type:

```swift
// Before
if case .choice(let choice, _, let confidence) = response.answers["label"] {
    print("Label: \(choice) (confidence: \(confidence))")
}
if case .noul(let probability) = response.answers["refund"] {
    print("Probability of a refund request: \(probability)")
}
if case .score(let score, _, _, _) = response.answers["urgency"] {
    print("Urgency: \(score) / 2")
}

// After
if let label = response.answers["label"]?.choice {
    print("Label: \(label.option) (confidence: \(label.confidence))")
}
if let refund = response.answers["refund"]?.noul {
    print("Probability of a refund request: \(refund.probability)")
}
if let urgency = response.answers["urgency"]?.score {
    print("Urgency: \(urgency.value) / 2")
}
```

### `KeepAlive` uses `Duration`

The type `KeepAlive.Duration` is gone, and the case `.duration` has a `Duration` value.
`.seconds`, `.minutes`, and `.hours` compile without a change,
but `.seconds(60)` and `.minutes(1)` are now equal.
They are thus the same element of a `Set` and the same key of a `Dictionary`,
and a dictionary literal that contains both stops the program.

```swift
// Before
let keepAlive = KeepAlive.duration(.minutes(10))

// After
let keepAlive = KeepAlive.duration(.seconds(600))
```

### The client does not use the main actor

`Client` was isolated to the main actor, so each response was decoded there.
You can now use a client from any task without `await` for the main actor.
If you extend `Client` with code for the main actor, isolate that code:

```swift
// Before
extension Client {
    func showVersion(in label: Label) async throws {
        label.text = try await version().version
    }
}

// After
extension Client {
    @MainActor
    func showVersion(in label: Label) async throws {
        label.text = try await version().version
    }
}
```

### `EmbedResponse` has optional properties

The properties `totalDuration`, `loadDuration`, and `promptEvalCount` are now optional,
because the server omits them when they are zero.

### Data URL functions are gone

Other packages, such as the MCP Swift SDK, added functions with the same names to `Data`,
so an app that used two of these packages could not call the functions.
Use a `Value` instead:

```swift
// Before
let url = image.dataURLEncoded(mimeType: "image/png")
let isDataURL = Data.isDataURL(string: url)
let content = Data.parseDataURL(url)?.data

// After
let url = Value.data(mimeType: "image/png", image).description
let isDataURL = Value.string(url).dataValue != nil
let content = Value.string(url).dataValue?.1
```

`isDataURL` checked only the form of the text.
`dataValue` is also `nil` if the client cannot decode the data, as in `data:image/png;base64,?`.

### Changes to initializers and references

These changes affect code that creates a response, such as a test or a preview:

- `ListModelsResponse.Model` requires `model`, the identifier of the model.
- The parameters `capabilities` of `ListModelsResponse.Model`
  and `promptEvalCachedCount` of `ChatResponse` and `GenerateResponse`, which version 1.10 added, are gone.
  Create the object, and then set the property.
- The durations and dates have the new types.

```swift
// Before
let model = Client.ListModelsResponse.Model(
    name: "llama3.2:latest", modifiedAt: "2025-10-26T17:15:24Z", size: 2_019_393_189,
    digest: "a80c4f17acd5", details: details)

// After
let model = Client.ListModelsResponse.Model(
    name: "llama3.2:latest", model: "llama3.2:latest", modifiedAt: Date(), size: 2_019_393_189,
    digest: "a80c4f17acd5", details: details)
```

Some functions and initializers have more parameters or overloads.
A reference to one of them,
such as `Client.init(session:host:userAgent:)`, `client.chat`, or `Chat.Message.tool`,
can stop compiling or have a different type, also if the reference has its labels.
Use a closure instead:

```swift
// Before
let messages = ["18.5 °C", "cloudy"].map(Chat.Message.tool)
let calls = functions.map(Chat.Message.ToolCall.init(function:))

// After
let messages = ["18.5 °C", "cloudy"].map { Chat.Message.tool($0) }
let calls = functions.map { Chat.Message.ToolCall(function: $0) }
```

### Changes in behavior

The compiler does not find these changes:

- **A duration divided by a number is still a duration.**
  The expression `duration / 1_000_000_000` compiles, but its result is now wrong.
  Search your code for `totalDuration`, `loadDuration`, `promptEvalDuration`, and `evalDuration`,
  and replace a division by a number, such as `/ 1_000_000_000` or `/ 1e9`, with `/ .seconds(1)`.
  Text that contains a duration or a date also changes.
- **Model operations throw errors.**
  If your code ignores the result, as in `_ = try await client.deleteModel("old")`,
  an error now stops the function. Catch the error where a failure is acceptable.
- **Extensions of `Client` do not run on the main actor.**
  In the Swift 5 language mode, the compiler does not always report this.
  Add `@MainActor` to an extension that uses the state of your app.
- **Streams throw when they are not complete.**
  If the server closes the connection before the last chunk, a stream throws an error
  with the code `.incompleteStream`. Before, the stream ended as if the response were complete.
  For an object that it cannot decode, a stream throws a `Client.Error` instead of a `DecodingError`.
- **The end of a loop stops the stream.**
  A second loop over the same stream, or a loop after `stream.first(where:)`,
  throws a `CancellationError`, also if the stream is complete.
  Before, it continued with the next chunk.
  Use one loop, or one iterator from `makeAsyncIterator()`.
- **Objects with a different order are not equal.**
  The operator `==` compares the order of the keys, as in `response.message == expected`.
  `JSONEncoder` and `JSONDecoder` do not keep the order,
  so a message that you save and read again can be different from the original message.
- **Values have a limit of 80 levels, and a response has a limit of 64 levels.**
  If objects and arrays are nested more deeply, as in the arguments of a tool call,
  the client throws an error with the code `.decodingFailed` for a response
  or `.invalidRequest` for a request.
  `JSONDecoder` and `JSONEncoder` throw an error for a `Value`.
  Before, `JSONDecoder` accepted 512 levels, but fewer levels could stop the program.
- **A response with the status 200 can be an error.**
  If a complete response contains an error from the server, the client throws it.
  Before, the client ignored the error if it could decode the response.
- **Cancelled requests throw a `CancellationError`.**
  Before, a cancelled request threw a `URLError`, and a cancelled stream ended without an error.
  If the task is already cancelled, the client sends nothing.
- **A request with a body stays at its origin.**
  If a server redirects such a request to a different scheme, host, or port with the status 307 or 308,
  the client throws an error that contains the new address.
  For `copyModel` and `deleteModel`, it also throws this error for the status 301, 302, or 303.
  At the same origin, these two functions follow a redirect
  only if it keeps the method and the endpoint, such as `/api/delete`.
  The part of the path before the endpoint can change.
  Use the part of the address before `/api` as the host.
  A redirect from `http` to `https` continues to work if the host is the same and has the default ports.
- **Dates must have the format of RFC 3339.**
  The strategy `iso8601WithFractionalSeconds` throws an error for a day that is not in the calendar,
  such as February 29, 2023, for the hour 24, and for `UTC` instead of `Z`.
- **Each text is a role.**
  `Role(rawValue:)` and `Chat.Message.init(from:)` accept a role that has no constant.
  To check a role, compare it with the constants.
- **A `userAgent` that is not valid stops each request.**
  If it contains a line break or a character that is not in Latin-1,
  the client throws an error with the code `.invalidRequest`.
  Before, `URLSession` cut or removed the value.
- **The client waits longer.**
  The default session waits for data for up to one hour. Before, it stopped after 60 seconds,
  which was too short to load a large model.
  Pass a `URLSession` to `Client.init` for a different limit.
- **The path of the host is kept.**
  For the host `https://example.com/ollama`, the client uses `https://example.com/ollama/api/chat`.
  Before, it removed `/ollama`. If your host ends with `/api`, remove that part.
- **Text that looks like a data URL stays text.**
  A string such as `data:text/plain;base64,SGk=` in a response is a `Value.string`, not a `Value.data`.
  The property `dataValue` decodes it.
- **Identifiers have a host.**
  For `hf.co/user/model`, `Model.ID` has the host `hf.co`, the namespace `user`, and the model `model`.
  Before, it had the namespace `hf.co` and the model `user/model`.
  An identifier with an empty host, namespace, or model, such as `user/`, is not valid.
  A literal or an interpolation that is not valid stops the program,
  so use `Model.ID(rawValue:)` for text from a user.
  Patterns ignore case, as `==` does.
  A pattern without a host, such as `user/model`, now also matches `hf.co/user/model`.
- **A complete schema for a tool keeps all of its keywords.**
  If the `parameters` of a `Tool` are a complete JSON Schema, version 1 removed keywords such as `$defs`.
- **Saved responses contain dates as text.**
  A response that you encode has its dates in the format of Ollama.
  The date strategy of the encoder has no effect, and version 1 cannot read these dates by default.
  Version 2 reads responses that version 1 saved. Use the default key strategies for both.
- **Types have more conformances.**
  All responses are `Hashable` and `Codable`, `Client.Error` is a `LocalizedError`,
  and `Chat.Message.Role` and `Model.Capability` are `CustomStringConvertible`.
  If you added one of these conformances, remove yours, because Swift ignores it.
  For your own text, use a property with a different name, such as `title`.

### Source compatibility in version 2

Later 2.x releases can add these without a new major version:

- Optional properties of requests and responses.
- Constants of `Chat.Message.Role`, `Model.Capability`, `Client.Error.Code`, `Client.DoneReason`,
  and `Think`, and types of System One answers.
- Functions, and overloads of functions.

To keep your code compatible, include a default case when you switch over these types,
and call functions instead of storing references to them, such as `client.embed(model:input:truncate:options:)`.

## License

This project is available under the MIT license.
See the [LICENSE](LICENSE.md) file for more info.
