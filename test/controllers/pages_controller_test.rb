require "test_helper"

class PagesControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  test "should get home" do
    get root_url
    assert_response :success
  end

  test "expense chart only includes expenses from the selected period" do
    sign_in users(:one)
    statement = users(:one).bank_statements.create!(
      bank_name: "Т-Банк",
      file_name: "chart.csv",
      status: "parsed"
    )
    statement.financial_transactions.create!(
      amount: 100,
      transaction_type: "expense",
      transaction_date: Date.new(2026, 10, 1),
      merchant: "Магазин"
    )
    statement.financial_transactions.create!(
      amount: 50,
      transaction_type: "income",
      transaction_date: Date.new(2026, 10, 2),
      merchant: "Зарплата"
    )
    statement.financial_transactions.create!(
      amount: 200,
      transaction_type: "expense",
      transaction_date: Date.new(2026, 10, 3),
      merchant: "Аптека"
    )

    get root_url(from: "2026-10-01", to: "2026-10-02")

    assert_response :success
    assert_select "svg#expense-chart[aria-label='Расходы по дням']"
    assert_select "svg#expense-chart rect", count: 2
  end

  test "financial insight requires authentication" do
    post financial_insight_url, params: { from: Date.current.beginning_of_month, to: Date.current }

    assert_redirected_to new_user_session_url
  end
end
