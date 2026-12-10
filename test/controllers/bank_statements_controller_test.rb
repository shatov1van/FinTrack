require "test_helper"
require "tempfile"

class BankStatementsControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  include ActiveJob::TestHelper

  test "archived statement can be reparsed from its retained source file" do
    sign_in users(:one)
    statement = users(:one).bank_statements.create!(
      bank_name: "Т-Банк",
      file_name: "statement.csv",
      source_format: "csv",
      status: "error"
    )
    statement.source_file.attach(
      io: StringIO.new("date,merchant,amount,transaction_type\n2026-10-01,SHOP,-10,expense\n"),
      filename: "statement.csv",
      content_type: "text/csv"
    )

    post archive_bank_statement_url(statement)
    post reparse_bank_statement_url(statement)
    perform_enqueued_jobs

    assert statement.reload.source_file.attached?
    assert_not statement.archived?
    assert_equal "parsed", statement.status
    assert_equal 1, statement.imported_count
  end

  test "reports a missing source file with an actionable error" do
    statement = users(:one).bank_statements.create!(
      bank_name: "Т-Банк",
      file_name: "missing.csv",
      status: "pending"
    )
    statement.source_file.attach(
      io: StringIO.new("date,merchant,amount\n2026-10-01,SHOP,-10\n"),
      filename: "missing.csv",
      content_type: "text/csv"
    )
    statement.source_file.blob.service.delete(statement.source_file.blob.key)

    ParseStatementJob.perform_now(statement)

    assert_equal "error", statement.reload.status
    assert_equal "Исходный файл отсутствует в хранилище. Загрузите выписку повторно.", statement.error_message
  end

  test "reuploading a missing source file restores the existing statement" do
    sign_in users(:one)
    csv = "date,merchant,amount,transaction_type\n2026-10-01,SHOP,-10,expense\n"
    statement = users(:one).bank_statements.create!(
      bank_name: "Т-Банк",
      file_name: "statement.csv",
      file_digest: Digest::SHA256.hexdigest(csv),
      source_format: "csv",
      status: "error",
      archived: true
    )
    statement.source_file.attach(
      io: StringIO.new(csv),
      filename: "statement.csv",
      content_type: "text/csv"
    )
    statement.source_file.blob.service.delete(statement.source_file.blob.key)

    file = Tempfile.new(["statement", ".csv"])
    file.write(csv)
    file.rewind
    upload = ActionDispatch::Http::UploadedFile.new(
      filename: "statement.csv",
      type: "text/csv",
      tempfile: file
    )

    post import_url, params: { statement_file: upload }
    perform_enqueued_jobs

    assert_redirected_to import_url
    assert_equal "parsed", statement.reload.status
    assert_not statement.archived?
    assert_equal 1, statement.imported_count
  ensure
    file&.close!
  end

  test "refreshes statements and dashboard pages automatically" do
    sign_in users(:one)

    get import_url
    assert_response :success
    assert_select '[data-controller~="polling"]'

    get bank_statements_url
    assert_response :success
    assert_select '[data-controller~="polling"]'

    get root_url
    assert_response :success
    assert_select 'turbo-frame#dashboard[data-turbo-action="advance"]' do
      assert_select '[data-controller~="polling"]'
      assert_select "turbo-frame#financial-insight", count: 0
    end
  end

  test "pagination keeps the selected transaction period in its links" do
    sign_in users(:one)
    statement = users(:one).bank_statements.create!(
      bank_name: "Т-Банк",
      file_name: "statement.csv",
      status: "parsed"
    )
    11.times do |index|
      statement.financial_transactions.create!(
        amount: 10,
        transaction_type: "expense",
        transaction_date: Date.new(2026, 10, index + 1),
        merchant: "Магазин #{index}"
      )
    end

    get root_url(from: "2026-10-01", to: "2026-10-31", page: 1)

    assert_response :success
    assert_select 'a[href*="from=2026-10-01"][href*="to=2026-10-31"][href*="page=2"]'
  end
end
