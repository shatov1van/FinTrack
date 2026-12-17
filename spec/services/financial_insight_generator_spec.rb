require "rails_helper"

RSpec.describe FinancialInsightGenerator do
  let(:user) { User.create!(email: "insight-user@fintrack.ru", password: "password123") }
  let(:statement) do
    BankStatement.create!(user:, bank_name: "Т-Банк", file_name: "statement.csv", status: "completed")
  end
  let(:http) { instance_double(Net::HTTP) }
  let(:polza_response) do
    response = Net::HTTPOK.new("1.1", "200", "OK")
    allow(response).to receive(:body).and_return(
      {
        choices: [
          {
            finish_reason: "stop",
            message: {
              content: {
                summary: "Основная часть расходов приходится на продукты.",
                observations: [ "Расходы на продукты составили 1 500 рублей." ],
                suggestions: [ "Сравните цены в магазинах." ]
              }.to_json
            }
          }
        ]
      }.to_json
    )
    response
  end

  before do
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with("POLZA_API_KEY").and_return("test-api-key")
    allow(ENV).to receive(:[]).with("POLZA_MODEL").and_return("openai/gpt-4o-mini")
    allow(Net::HTTP).to receive(:start).and_yield(http)
    allow(http).to receive(:request).and_return(polza_response)
  end

  it "sends only period aggregates to Polza and returns the structured feedback" do
    category = Category.create!(name: "Продукты", color: "#3b82f6", kind: "expense")
    statement.financial_transactions.create!(
      amount: 1_500,
      transaction_type: "expense",
      transaction_date: Date.new(2026, 11, 3),
      merchant: "PRIVATE MERCHANT NAME",
      category:
    )
    statement.financial_transactions.create!(
      amount: 10_000,
      transaction_type: "income",
      transaction_date: Date.new(2026, 11, 4),
      merchant: "PRIVATE SALARY DESCRIPTION"
    )
    another_user = User.create!(email: "another-user@fintrack.ru", password: "password123")
    another_statement = BankStatement.create!(
      user: another_user,
      bank_name: "Т-Банк",
      file_name: "another-statement.csv",
      status: "completed"
    )
    another_statement.financial_transactions.create!(
      amount: 99_999,
      transaction_type: "expense",
      transaction_date: Date.new(2026, 11, 5),
      merchant: "ANOTHER USERS TRANSACTION"
    )

    expect(http).to receive(:request) do |request|
      expect(request["Authorization"]).to eq("Bearer test-api-key")
      expect(request.path).to eq("/api/v1/chat/completions")
      payload = JSON.parse(request.body)
      expect(payload.fetch("model")).to eq("openai/gpt-4o-mini")
      prompt = payload.dig("messages", 0, "content")
      expect(prompt).to include("Продукты", "1500.0", "10000.0")
      expect(prompt).not_to include(
        "PRIVATE MERCHANT NAME",
        "PRIVATE SALARY DESCRIPTION",
        "99999.0",
        "ANOTHER USERS TRANSACTION"
      )
      polza_response
    end

    result = described_class.new(
      user:,
      from: Date.new(2026, 11, 1),
      to: Date.new(2026, 11, 30)
    ).call

    expect(result.fetch("summary")).to include("Основная часть расходов")
    expect(result.fetch("observations")).to eq([ "Расходы на продукты составили 1 500 рублей." ])
    expect(result.fetch("suggestions")).to eq([ "Сравните цены в магазинах." ])
  end

  it "raises a clear error when Polza rejects the request" do
    response = Net::HTTPTooManyRequests.new("1.1", "429", "Too Many Requests")
    allow(http).to receive(:request).and_return(response)

    generator = described_class.new(user:, from: Date.current.beginning_of_month, to: Date.current)

    expect { generator.call }.to raise_error(FinancialInsightGenerator::Error, /HTTP 429/)
  end

  it "parses a JSON response wrapped in a code fence" do
    insight_json = {
      summary: "Расходы стабильны.",
      observations: [],
      suggestions: []
    }.to_json
    response = Net::HTTPOK.new("1.1", "200", "OK")
    allow(response).to receive(:body).and_return(
      {
        choices: [
          {
            finish_reason: "stop",
            message: {
              content: "```json\n#{insight_json}\n```"
            }
          }
        ]
      }.to_json
    )
    allow(http).to receive(:request).and_return(response)

    result = described_class.new(user:, from: Date.current.beginning_of_month, to: Date.current).call

    expect(result).to eq(
      "summary" => "Расходы стабильны.",
      "observations" => [],
      "suggestions" => []
    )
  end

  it "reports when Polza truncates the response at the token limit" do
    response = Net::HTTPOK.new("1.1", "200", "OK")
    allow(response).to receive(:body).and_return(
      { choices: [ { finish_reason: "length", message: { content: "" } } ] }.to_json
    )
    allow(http).to receive(:request).and_return(response)
    generator = described_class.new(user:, from: Date.current.beginning_of_month, to: Date.current)

    expect { generator.call }.to raise_error(FinancialInsightGenerator::Error, /обрезал ответ/)
  end

  it "fails explicitly when the API key is not configured" do
    allow(ENV).to receive(:[]).with("POLZA_API_KEY").and_return(nil)
    generator = described_class.new(user:, from: Date.current.beginning_of_month, to: Date.current)

    expect { generator.call }.to raise_error(FinancialInsightGenerator::Error, /POLZA_API_KEY/)
  end

  it "fails explicitly when the model is not configured" do
    allow(ENV).to receive(:[]).with("POLZA_MODEL").and_return(nil)
    generator = described_class.new(user:, from: Date.current.beginning_of_month, to: Date.current)

    expect { generator.call }.to raise_error(FinancialInsightGenerator::Error, /POLZA_MODEL/)
  end
end
