class PagesController < ApplicationController
  BANK_SIGNATURES = {
    "Сбербанк" => /сбербанк|sberbank/i,
    "Т-Банк" => /т-?банк|t-?bank|tinkoff/i,
    "Альфа-Банк" => /альфа.?банк|alfa.?bank/i,
    "ВТБ" => /\bвтб\b|\bvtb\b/i,
    "Газпромбанк" => /газпромбанк|gazprombank/i,
    "Райффайзенбанк" => /райффайзен|raiffeisen/i,
    "Россельхозбанк" => /россельхозбанк|rshb/i,
    "Совкомбанк" => /совкомбанк|sovcombank/i,
    "МКБ" => /\bмкб\b|moscow credit/i,
    "Росбанк" => /росбанк|rosbank/i
  }.freeze

  before_action :authenticate_user!, only: %i[import financial_insight]

  def home
    return unless user_signed_in?

    @user = current_user
    @from = parse_date(params[:from]) || Date.current.beginning_of_month
    @to = parse_date(params[:to]) || Date.current
    @bank_name = params[:bank_name].presence
    @transactions = filtered_transactions
    @page = [ params.fetch(:page, 1).to_i, 1 ].max
    @recent_transactions = @transactions.includes(:category).order(transaction_date: :desc, transaction_time: :desc, id: :desc).limit(10).offset((@page - 1) * 10)
    @has_next_page = @transactions.offset(@page * 10).exists?
    @total_income = @transactions.where(transaction_type: "income").sum(:amount)
    @total_expenses = @transactions.where(transaction_type: "expense").sum(:amount)
    @category_totals = @transactions.where(transaction_type: "expense").group("categories.name").joins(:category).sum(:amount).sort_by { |_name, amount| -amount }
    @expense_chart_bucket = expense_chart_bucket
    @expense_chart_data = build_expense_chart(@expense_chart_bucket)
    @expense_chart_title = {
      day: "Расходы по дням",
      week: "Расходы по неделям",
      month: "Расходы по месяцам",
      year: "Расходы по годам"
    }.fetch(@expense_chart_bucket)
    @expense_chart_label_interval = { day: 7, week: 4, month: 2, year: 1 }.fetch(@expense_chart_bucket)
    @expense_chart_date_format = { day: "%d.%m", week: "%d.%m", month: "%b %Y", year: "%Y" }.fetch(@expense_chart_bucket)
  end

  def import
    return unless request.post?

    validate_upload!
    digest = Digest::SHA256.file(params[:statement_file].tempfile.path).hexdigest
    existing_statement = current_user.bank_statements.find_by(file_digest: digest)
    if existing_statement
      raise StatementImporter::Error, "Этот файл уже импортирован." if source_file_available?(existing_statement)

      existing_statement.update!(
        bank_name: params[:bank_name].presence || existing_statement.bank_name.presence || detect_bank(params[:statement_file]),
        file_name: params[:statement_file].original_filename,
        source_format: File.extname(params[:statement_file].original_filename).delete(".").downcase,
        status: "pending",
        archived: false,
        error_message: nil,
        imported_count: 0,
        duplicate_count: 0
      )
      existing_statement.source_file.attach(params[:statement_file])
      ParseStatementJob.perform_later(existing_statement)
      return redirect_to import_path, notice: "Исходный файл восстановлен, повторная обработка запущена."
    end

    statement = current_user.bank_statements.create!(
      bank_name: params[:bank_name].presence || detect_bank(params[:statement_file]),
      file_name: params[:statement_file].original_filename,
      file_digest: digest,
      source_format: File.extname(params[:statement_file].original_filename).delete(".").downcase,
      status: "pending"
    )
    statement.source_file.attach(params[:statement_file])
    ParseStatementJob.perform_later(statement)
    redirect_to import_path, notice: "Выписка принята в обработку."
  rescue StatementImporter::Error => e
    redirect_to import_path, alert: e.message
  rescue ActiveRecord::RecordInvalid => e
    redirect_to import_path, alert: e.record.errors.full_messages.to_sentence
  end

  def financial_insight
    @from = parse_date(params[:from])
    @to = parse_date(params[:to])
    @bank_name = params[:bank_name].presence

    if @from.blank? || @to.blank? || @to < @from
      return render_financial_insight(error: "Укажите корректный период для анализа.", status: :unprocessable_entity)
    end

    return render_financial_insight(error: "За выбранный период операций нет.") unless filtered_transactions.exists?

    insight = FinancialInsightGenerator.new(
      user: current_user,
      from: @from,
      to: @to,
      bank_name: @bank_name
    ).call

    render_financial_insight(insight:)
  rescue FinancialInsightGenerator::Error => e
    Rails.logger.error("Financial insight generation failed: #{e.message}")
    render_financial_insight(error: e.message, status: :service_unavailable)
  end

  private

  def render_financial_insight(insight: nil, error: nil, status: :ok)
    render partial: "pages/financial_insight",
           locals: { insight:, error:, from: @from, to: @to, bank_name: @bank_name },
           status:
  end

  def validate_upload!
    StatementImporter.new(user: current_user, uploaded_file: params[:statement_file]).send(:validate_file!)
  end

  def source_file_available?(statement)
    return false unless statement.source_file.attached?

    blob = statement.source_file.blob
    blob.service.exist?(blob.key)
  end

  def filtered_transactions
    current_user.financial_transactions
      .joins(:bank_statement)
      .where(bank_statements: { archived: false })
      .then { |scope| @bank_name ? scope.where(bank_statements: { bank_name: @bank_name }) : scope }
      .where(transaction_date: @from..@to)
  end

  def expense_chart_bucket
    period_days = (@to - @from).to_i + 1
    return :day if period_days <= 45
    return :week if period_days <= 365
    return :month if period_days <= 365 * 5

    :year
  end

  def build_expense_chart(bucket)
    grouping = case bucket
    when :day then :transaction_date
    when :week then Arel.sql("DATE_TRUNC('week', transaction_date)::date")
    when :month then Arel.sql("DATE_TRUNC('month', transaction_date)::date")
    when :year then Arel.sql("DATE_TRUNC('year', transaction_date)::date")
    end
    totals_by_date = @transactions.where(transaction_type: "expense")
      .group(grouping)
      .sum(:amount)
      .transform_keys(&:to_date)

    date = chart_bucket_start(@from, bucket)
    last_date = chart_bucket_start(@to, bucket)
    chart = []
    while date <= last_date
      chart << { date:, amount: totals_by_date.fetch(date, 0).to_f }
      date = chart_bucket_next(date, bucket)
    end
    chart
  end

  def chart_bucket_start(date, bucket)
    case bucket
    when :day then date
    when :week then date.beginning_of_week
    when :month then date.beginning_of_month
    when :year then date.beginning_of_year
    end
  end

  def chart_bucket_next(date, bucket)
    case bucket
    when :day then date + 1
    when :week then date + 7
    when :month then date.next_month
    when :year then date.next_year
    end
  end

  def detect_bank(uploaded_file)
    filename = utf8_text(uploaded_file.original_filename)
    BANK_SIGNATURES.each { |bank, signature| return bank if filename.match?(signature) }

    extension = File.extname(filename).downcase
    if %w[.csv .txt].include?(extension)
      sample = utf8_text(File.binread(uploaded_file.tempfile.path).byteslice(0, 10_000))
      return BANK_SIGNATURES.find { |_bank, signature| sample.match?(signature) }&.first || "Другой"
    end
    return unless extension == ".pdf"

    sample = utf8_text(PDF::Reader.new(uploaded_file.tempfile.path).pages.first&.text.to_s.first(10_000))
    BANK_SIGNATURES.find { |_bank, signature| sample.match?(signature) }&.first
  rescue PDF::Reader::MalformedPDFError, ArgumentError, EncodingError
    nil
  end

  def utf8_text(value)
    value.to_s.force_encoding(Encoding::UTF_8).scrub
  end

  def parse_date(value)
    Date.parse(value.to_s) if value.present?
  rescue Date::Error
    nil
  end
end
