require "test_helper"

class PagesControllerTest < ActionDispatch::IntegrationTest
  test "should get home" do
    get root_url
    assert_response :success
  end

  test "financial insight requires authentication" do
    post financial_insight_url, params: { from: Date.current.beginning_of_month, to: Date.current }

    assert_redirected_to new_user_session_url
  end
end
